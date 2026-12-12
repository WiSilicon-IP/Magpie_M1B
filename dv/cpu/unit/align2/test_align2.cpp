// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
#include "Valign2.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <iostream>
#include <optional>
#include <random>
#include <stdexcept>
#include <vector>

struct Block {
    uint32_t pc;
    uint64_t data;
    unsigned start = 0;
    bool tail = false;
    int prediction = -1;
    bool len32 = false;
    uint32_t target = 0;

    uint16_t half(unsigned slot) const { return data >> (16 * slot); }
};

struct Instruction {
    uint32_t pc;
    uint32_t raw;
    bool is16;
    bool taken;
    uint32_t target;
    bool fault = false;
};

struct DecodedBlock {
    std::vector<Instruction> instructions;
    std::optional<Instruction> residue;
};

// Scalar reference: expand an entire queue entry into a list before modeling
// either output lane or consumer handshakes.
static DecodedBlock decode(const Block& block, std::optional<Instruction> carry)
{
    DecodedBlock decoded;
    unsigned slot = block.start;
    if (carry) {
        Instruction insn = *carry;
        if (block.pc != insn.pc + uint32_t{2} || block.tail != insn.taken ||
            (!block.tail && block.start != 0)) {
            insn.fault = true;
            decoded.instructions.push_back(insn);
            return decoded;
        }
        insn.raw |= uint32_t{block.half(0)} << 16;
        if (!block.tail && block.prediction == 0) {
            insn.taken = true;
            insn.target = block.target;
        }
        decoded.instructions.push_back(insn);
        if (insn.taken) return decoded;
        slot = 1;
    }
    if (block.tail) return decoded;

    while (slot < 4) {
        const auto half = block.half(slot);
        const unsigned length = (half & 3) == 3 ? 2 : 1;
        const uint32_t pc = block.pc + 2 * slot;
        const int start = static_cast<int>(slot);
        const bool taken = block.prediction >= start &&
                           block.prediction < start + static_cast<int>(length);
        Instruction insn{pc, half, length == 1, taken, block.target};
        if (slot + length > 4) {
            if (!taken || block.len32) {
                decoded.residue = insn;
                break;
            }
            insn.fault = true;
        } else if (length == 2) {
            insn.raw |= uint32_t{block.half(slot + 1)} << 16;
        }
        decoded.instructions.push_back(insn);
        if (taken) break;
        slot += length;
    }
    return decoded;
}

class Bench {
    Valign2 dut;
    std::optional<Block> head;
    std::optional<Instruction> residue;
    DecodedBlock decoded;
    size_t offset = 0;
    uint64_t cycles = 0;
    uint32_t seed;

    void edge()
    {
        dut.clk = 1;
        dut.eval();
        dut.clk = 0;
        dut.eval();
    }

    void require(bool ok, const char* field, unsigned lane = 0) const
    {
        if (!ok) {
            std::cerr << "seed=" << seed << " cycle=" << cycles
                      << " lane=" << lane << " offset=" << offset
                      << " take=" << unsigned(dut.take_count)
                      << " flush=" << unsigned(dut.flush);
            if (head) {
                std::cerr << " base=0x" << std::hex << head->pc
                          << " data=0x" << head->data << std::dec
                          << " start=" << head->start << " tail=" << head->tail
                          << " pred=" << head->prediction;
            }
            std::cerr << '\n';
            throw std::runtime_error(field);
        }
    }

public:
    uint64_t checked = 0;
    uint64_t pairs = 0;
    uint64_t spans = 0;
    uint64_t predicted = 0;
    uint64_t redirects = 0;
    uint64_t odd_redirects = 0;
    uint64_t stalls = 0;
    uint64_t partial_takes = 0;

    explicit Bench(uint32_t seed_value) : seed(seed_value)
    {
        dut.clk = 0;
        dut.resetn = 0;
        dut.flush = 0;
        dut.block_valid = 0;
        dut.take_count = 0;
        dut.eval();
        edge();
        dut.resetn = 1;
    }

    void offer(Block block)
    {
        require(!head, "replaced stalled head");
        head = block;
        decoded = decode(block, residue);
        offset = 0;
    }

    bool pending() const { return head.has_value(); }

    void tick(unsigned take, bool flush = false)
    {
        ++cycles;
        dut.flush = flush;
        dut.take_count = take;
        dut.block_valid = pending();
        if (head) {
            dut.block_pc = head->pc >> 3;
            dut.block_data = head->data;
            dut.block_start = head->start;
            dut.block_tail = head->tail;
            dut.block_pred_taken = head->prediction >= 0;
            dut.block_pred_slot = static_cast<unsigned>(head->prediction) & 3;
            dut.block_pred_len32 = head->len32;
            dut.block_pred_target = head->target;
        }
        dut.eval();

        unsigned available = 0;
        unsigned valid = 0;
        unsigned faults = 0;
        if (head && !flush) {
            for (unsigned lane = 0; lane < 2 && offset + lane < decoded.instructions.size(); ++lane) {
                const auto& expected = decoded.instructions[offset + lane];
                const uint32_t pc = lane ? dut.out_pc1 : dut.out_pc0;
                require(pc == expected.pc, "PC mismatch", lane);
                if (expected.fault) {
                    faults |= 1u << lane;
                    break;
                }
                ++available;
                valid |= 1u << lane;
                const uint32_t raw = lane ? dut.out_raw1 : dut.out_raw0;
                const uint32_t target = lane ? dut.out_pred_target1 : dut.out_pred_target0;
                require(raw == expected.raw, "raw bits mismatch", lane);
                require(bool(dut.out_is16 & (1u << lane)) == expected.is16, "is16 mismatch", lane);
                require(bool(dut.out_pred_taken & (1u << lane)) == expected.taken,
                        "prediction mismatch", lane);
                if (expected.taken) require(target == expected.target, "target mismatch", lane);
            }
        }
        require(dut.out_valid == valid, "valid mask mismatch");
        require(dut.out_bad_span == faults, "bad-span mask mismatch");

        const unsigned accepted = std::min(available, take);
        const bool ready = head && !flush && offset + accepted == decoded.instructions.size();
        require(bool(dut.block_ready) == ready, "block_ready mismatch");
        for (unsigned lane = 0; lane < accepted; ++lane) {
            const auto& insn = decoded.instructions[offset + lane];
            ++checked;
            spans += !insn.is16 && (insn.pc & 7) == 6;
            predicted += insn.taken;
        }
        pairs += accepted == 2;
        stalls += take == 0 && available != 0;
        partial_takes += available == 2 && accepted == 1;
        offset += accepted;
        edge();

        if (flush) {
            head.reset();
            residue.reset();
            ++redirects;
        } else if (ready) {
            head.reset();
            residue = decoded.residue;
        }
    }
};

static uint64_t pack(std::array<uint16_t, 4> halves)
{
    uint64_t result = 0;
    for (unsigned slot = 0; slot < halves.size(); ++slot)
        result |= uint64_t{halves[slot]} << (16 * slot);
    return result;
}

static void directed()
{
    Bench b(0);
    const uint64_t compressed = pack({0x1111, 0x2222, 0x3331, 0x4442});
    const uint64_t crossing = pack({0x1111, 0x2222, 0x3331, 0x1233});

    b.offer({0, pack({0x1233, 0xabcd, 0x2221, 0x4442})});
    b.tick(0); b.tick(1); b.tick(2); // Mixed pair, then two compressed instructions.
    b.tick(2, true);
    b.offer({0x10, compressed, 1, false, 0, false, 0x80});
    b.tick(1); b.tick(0); b.tick(2); // Odd entry ignores earlier prediction.
    b.offer({0x18, crossing, 3});
    b.tick(0); b.tick(2); // Save residue without a consumer take.
    b.offer({0x20, compressed, 3});
    b.tick(1, true); // Flush live residue and a valid queue head.
    b.offer({0x28, compressed, 2});
    b.tick(2);

    b.offer({0xfffffff8, crossing});
    b.tick(2); b.tick(1); b.tick(2); // Wait for the continuation across PC wrap.
    b.offer({0, compressed});
    b.tick(0); b.tick(2); b.tick(2); // Residue in lane 0 and slot 1 in lane 1.
    b.offer({8, crossing, 2, false, 3, true, 0x102});
    b.tick(2);
    b.offer({16, compressed, 0, true, 0, false, 0x300});
    b.tick(0); b.tick(2); // Predicted crossing preserves original target, drops tail remainder.
    b.offer({0x100, compressed, 1});
    b.tick(2); b.tick(2);

    b.offer({0x108, compressed, 0, false, 0, false, 0x200});
    b.tick(2); // Taken in lane 0 suppresses lane 1.
    b.offer({0x200, pack({0x1111, 0x1233, 0xabcd, 0x4442}), 0, false, 2, true, 0x300});
    b.tick(1); b.tick(0); b.tick(2); // Taken in lane 1, BTB slot on upper half.
    b.offer({0x300, compressed, 0, false, 3, true, 0x410});
    b.tick(2); b.tick(2);
    b.offer({0x308, compressed, 0, true});
    b.tick(0); // Stale BTB length fetched an unused tail.

    b.offer({0x410, crossing, 2, false, 3, false, 0x600});
    b.tick(0); b.tick(2); b.tick(2); // Bad span in lane 1 becomes oldest.
    b.tick(2, true);
    b.offer({0x410, crossing, 3});
    b.tick(0);
    b.offer({0x600, compressed});
    b.tick(2); // Nonadjacent entry cannot complete the residue.
    b.tick(2, true);
    b.offer({0x410, crossing, 3});
    b.tick(0);
    b.offer({0x418, compressed, 0, false, 0, false, 0x700});
    b.tick(2); // Continuation slot 0 can carry a prediction.
    b.offer({0x700, compressed});
    b.tick(1); b.tick(2, true); // Flush a partially consumed block.

    if (b.pending()) throw std::runtime_error("unfinished directed sequence");
    std::cout << "directed PASS checked=" << b.checked << " pairs=" << b.pairs
              << " spans=" << b.spans << '\n';
}

static uint64_t random_run(uint32_t seed)
{
    Bench b(seed);
    std::mt19937 rng(seed);
    uint32_t pc = 0;
    unsigned start = 0;
    bool continuation = false;
    bool tail = false;
    uint32_t tail_target = 0;
    const auto redirect = [&] {
        b.tick(2, true);
        pc = rng() & ~7u;
        start = rng() % 4;
        b.odd_redirects += start % 2;
        continuation = tail = false;
    };
    redirect();

    while (b.checked < 260000) {
        if (rng() % 4 == 0) b.tick(rng() % 3); // Input bubble.
        Block block{pc, 0, start, tail};
        const bool predict = !tail && rng() % 3 == 0;
        if (predict) {
            block.prediction = rng() % 4;
            block.target = rng() & ~1u;
        }

        std::array<uint16_t, 4> halves;
        for (auto& half : halves) half = rng();
        unsigned slot = continuation ? 1 : start;
        bool taken = continuation && block.prediction == 0;
        bool crosses = false;
        while (!tail && !taken && slot < 4) {
            const bool wide = rng() % 2;
            halves[slot] = (halves[slot] & ~3u) | (wide ? 3u : rng() % 3);
            const int prediction_offset = block.prediction - static_cast<int>(slot);
            taken = prediction_offset == 0 || (wide && prediction_offset == 1);
            if (taken) block.len32 = wide;
            crosses = slot == 3 && wide;
            slot += wide ? 2 : 1;
        }
        block.data = pack(halves);
        b.offer(block);
        bool flushed = false;
        while (b.pending()) {
            if (rng() % 61 == 0) {
                redirect();
                flushed = true;
            } else {
                b.tick(rng() % 3);
            }
        }
        if (flushed) continue;

        if (tail || (taken && !crosses)) {
            const uint32_t target = tail ? tail_target : block.target;
            pc = target & ~7u;
            start = (target >> 1) & 3;
            tail = continuation = false;
        } else {
            pc += 8;
            start = 0;
            continuation = crosses;
            tail = taken && crosses;
            if (tail) tail_target = block.target;
        }
    }

    std::cout << "seed=" << seed << " PASS checked=" << b.checked
              << " pairs=" << b.pairs << " spans=" << b.spans
              << " predicted=" << b.predicted << " redirects=" << b.redirects
              << " odd_redirects=" << b.odd_redirects << " stalls=" << b.stalls
              << " take_one_of_two=" << b.partial_takes << '\n';
    return b.checked;
}

int main()
{
    try {
        directed();
        uint64_t total = 0;
        for (uint32_t seed : {1, 23, 2026, 65537}) total += random_run(seed);
        if (total < 1000000) throw std::runtime_error("insufficient random checks");
        std::cout << "PASS random checked=" << total << '\n';
    } catch (const std::exception& error) {
        std::cerr << "FAIL " << error.what() << '\n';
        return 1;
    }
}
