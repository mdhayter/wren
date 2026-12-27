// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

//! Debugs hw/wren/sw/tests/rv_dm_debug_test.c through rv_dm, with OpenOCD and a JTAG adapter on
//! rv_dm's pads: breakpoints, registers, memory, single steps, many halts at any time, resets
//! and the TRST_N wire. The program checks its own results meanwhile.

use std::fs;
use std::path::PathBuf;
use std::thread::sleep;
use std::time::Duration;

use anyhow::{Context, Result, ensure};
use clap::Parser;

use opentitanlib::app::{TransportWrapper, UartRx};
use opentitanlib::execute_test;
use opentitanlib::io::jtag::{Jtag, JtagTap, RiscvCsr, RiscvGpr, RiscvReg};
use opentitanlib::io::uart::Uart;
use opentitanlib::test_utils::init::InitializeTest;
use opentitanlib::test_utils::object::symbol_addr;
use opentitanlib::uart::console::UartConsole;

#[derive(Debug, Parser)]
struct Opts {
    #[command(flatten)]
    init: InitializeTest,

    /// Console receive timeout.
    #[arg(long, value_parser = humantime::parse_duration, default_value = "10s")]
    timeout: Duration,

    /// Path to the ELF file of the program on the device.
    #[arg(long)]
    firmware_elf: PathBuf,

    /// How often to halt the running program.
    #[arg(long, default_value_t = 100)]
    halts: u32,

    /// How often to reset and halt the running program.
    #[arg(long, default_value_t = 20)]
    resets: u32,
}

/// Addresses in the program.
struct Symbols {
    stop: u32,
    scratch: u32,
    rounds: u32,
    wrong: u32,
    round_fn: u32,
    steps_fn: u32,
}

const DPC: RiscvReg = RiscvReg::Csr(RiscvCsr::DPC);
const MSCRATCH: RiscvReg = RiscvReg::Csr(RiscvCsr::MSCRATCH);
/// The first instruction, in the ROM: the same on all tops.
const RESET_PC: u32 = 0x8080;
const HALT_TIMEOUT: Duration = Duration::from_secs(2);
const PATTERNS: [u32; 8] = [
    0x00000000, 0xffffffff, 0x55555555, 0xaaaaaaaa, 0x12345678, 0xfedcba98, 0x00000001, 0x80000000,
];
/// No top has anything here.
const UNMAPPED: u32 = 0xf000_0000;
/// OpenOCD's names for the ways to memory: rv_dm's own bus port, and the core.
const MEM_ACCESS: [&str; 2] = ["sysbus", "progbuf"];

fn read_word(jtag: &mut dyn Jtag, addr: u32) -> Result<u32> {
    let mut word = [0u32];
    ensure!(
        jtag.read_memory32(addr, &mut word)? == 1,
        "no data from {addr:#x}"
    );
    Ok(word[0])
}

fn set_mem_access(jtag: &mut dyn Jtag, way: &str) -> Result<()> {
    let response = jtag
        .as_raw()?
        .execute(&format!("riscv set_mem_access {way}"))?;
    ensure!(response.is_empty(), "set_mem_access {way}: '{response}'");
    Ok(())
}

/// Lets the program run to a breakpoint, and removes it.
fn run_to(jtag: &mut dyn Jtag, addr: u32) -> Result<()> {
    jtag.set_breakpoint(addr, /* hw= */ true)?;
    jtag.resume()?;
    jtag.wait_halt(HALT_TIMEOUT)?;
    let pc = jtag.read_riscv_reg(&DPC)?;
    ensure!(
        pc == addr,
        "halted at {pc:#x}, not at the breakpoint {addr:#x}"
    );
    jtag.remove_breakpoint(addr)
}

fn test_breakpoints(jtag: &mut dyn Jtag, sym: &Symbols) -> Result<()> {
    // Twice at the same place, one round of the program apart.
    run_to(jtag, sym.round_fn)?;
    let first = jtag.read_riscv_reg(&RiscvReg::Gpr(RiscvGpr::A0))?;
    run_to(jtag, sym.steps_fn)?;
    run_to(jtag, sym.round_fn)?;
    let second = jtag.read_riscv_reg(&RiscvReg::Gpr(RiscvGpr::A0))?;
    ensure!(
        second == first.wrapping_add(1),
        "round {second} after round {first}"
    );
    let rounds = read_word(jtag, sym.rounds)?;
    ensure!(rounds == second, "a0 has round {second}, memory {rounds}");
    Ok(())
}

fn test_registers(jtag: &mut dyn Jtag) -> Result<()> {
    use RiscvGpr::*;
    let regs = [
        RA, SP, GP, TP, T0, T1, T2, FP, S1, A0, A1, A2, A3, A4, A5, A6, A7, S2, S3, S4, S5, S6, S7,
        S8, S9, S10, S11, T3, T4, T5, T6,
    ]
    .map(RiscvReg::Gpr);
    let mut saved = vec![];
    for reg in &regs {
        saved.push(jtag.read_riscv_reg(reg)?);
    }
    // All of them hold different values at the same time, then the inverse.
    for invert in [0, u32::MAX] {
        let value = |i: usize| (i as u32 + 1).wrapping_mul(0x0123_4567) ^ invert;
        for (i, reg) in regs.iter().enumerate() {
            jtag.write_riscv_reg(reg, value(i))?;
        }
        for (i, reg) in regs.iter().enumerate() {
            let got = jtag.read_riscv_reg(reg)?;
            ensure!(
                got == value(i),
                "{}: {got:#x}, not {:#x}",
                reg.name(),
                value(i)
            );
        }
    }
    for (reg, value) in regs.iter().zip(saved) {
        jtag.write_riscv_reg(reg, value)?;
    }
    Ok(())
}

fn test_memory(jtag: &mut dyn Jtag, sym: &Symbols) -> Result<()> {
    // Written one way and read the other, so that both must be right.
    for (round, (write, read)) in [(0, 1), (1, 0), (0, 0), (1, 1)].into_iter().enumerate() {
        let mut data = PATTERNS;
        data.rotate_left(round);
        set_mem_access(jtag, MEM_ACCESS[write])?;
        jtag.write_memory32(sym.scratch, &data)?;
        // One byte in the middle of a word.
        jtag.write_memory(sym.scratch + 5, &[0x3c])?;
        data[1] = (data[1] & 0xffff_00ff) | 0x3c00;
        set_mem_access(jtag, MEM_ACCESS[read])?;
        let mut got = [0u32; PATTERNS.len()];
        ensure!(
            jtag.read_memory32(sym.scratch, &mut got)? == got.len(),
            "short read"
        );
        ensure!(
            got == data,
            "{} to {}: {got:x?}, not {data:x?}",
            MEM_ACCESS[write],
            MEM_ACCESS[read]
        );
    }
    // An address with nothing there is refused, and the next access works.
    for way in MEM_ACCESS {
        set_mem_access(jtag, way)?;
        ensure!(
            read_word(jtag, UNMAPPED).is_err(),
            "{way}: {UNMAPPED:#x} could be read"
        );
        read_word(jtag, sym.scratch).with_context(|| format!("{way}, after a bad address"))?;
    }
    set_mem_access(jtag, MEM_ACCESS[0])
}

fn test_steps(jtag: &mut dyn Jtag, sym: &Symbols) -> Result<()> {
    run_to(jtag, sym.steps_fn)?;
    let ra = jtag.read_riscv_reg(&RiscvReg::Gpr(RiscvGpr::RA))?;
    // The branch at 8 is taken, to 16; the one at 20 is not.
    for next in [4, 8, 16, 20, 24]
        .map(|offset| sym.steps_fn + offset)
        .into_iter()
        .chain([ra])
    {
        jtag.step()?;
        let pc = jtag.read_riscv_reg(&DPC)?;
        ensure!(pc == next, "a step to {pc:#x}, not {next:#x}");
    }
    let t0 = jtag.read_riscv_reg(&RiscvReg::Gpr(RiscvGpr::T0))?;
    ensure!(t0 == 7, "t0 is {t0} after the steps, not 7");
    Ok(())
}

fn test_halts(jtag: &mut dyn Jtag, sym: &Symbols, halts: u32) -> Result<()> {
    let before = read_word(jtag, sym.rounds)?;
    let mut pcs = std::collections::BTreeSet::new();
    for i in 0..halts {
        jtag.resume()?;
        // Different times, the same in every run.
        sleep(Duration::from_micros(u64::from(i * 7919 % 20_000)));
        jtag.halt()?;
        jtag.wait_halt(HALT_TIMEOUT)?;
        pcs.insert(jtag.read_riscv_reg(&DPC)?);
        match i % 4 {
            0 => jtag.step()?,
            1 | 2 => {
                set_mem_access(jtag, MEM_ACCESS[(i % 4 - 1) as usize])?;
                jtag.write_memory32(sym.scratch, &[i])?;
                let got = read_word(jtag, sym.scratch)?;
                ensure!(got == i, "halt {i}: read {got:#x} from memory");
            }
            _ => {
                jtag.read_riscv_reg(&RiscvReg::Csr(RiscvCsr::MSTATUS))?;
            }
        }
    }
    let rounds = read_word(jtag, sym.rounds)?.wrapping_sub(before);
    let wrong = read_word(jtag, sym.wrong)?;
    log::info!(
        "{halts} halts at {} addresses, in {rounds} rounds, {wrong} wrong",
        pcs.len()
    );
    ensure!(rounds > 0, "the program made no progress between the halts");
    ensure!(wrong == 0, "{wrong} wrong results");
    ensure!(halts < 20 || pcs.len() >= 5, "only halted at {pcs:x?}");
    Ok(())
}

/// "reset halt" at different times stops the core at its first instruction, with its state cleared.
/// Then the program starts again.
fn test_reset(
    jtag: &mut dyn Jtag,
    uart: &dyn Uart,
    sym: &Symbols,
    resets: u32,
    timeout: Duration,
) -> Result<()> {
    jtag.halt()?;
    jtag.wait_halt(HALT_TIMEOUT)?;
    ensure!(
        read_word(jtag, sym.stop)? == 1,
        "the program lost debug_stop"
    );
    for i in 0..resets {
        jtag.write_riscv_reg(&MSCRATCH, 0x5a5a_0000 | i)?;
        jtag.resume()?;
        sleep(Duration::from_millis(u64::from(i * 7 % 50)));
        jtag.reset(/* run= */ false)
            .with_context(|| format!("reset halt {i}"))?;
        let pc = jtag.read_riscv_reg(&DPC)?;
        ensure!(
            pc == RESET_PC,
            "reset {i}: halted at {pc:#x}, not at {RESET_PC:#x}"
        );
        let mscratch = jtag.read_riscv_reg(&MSCRATCH)?;
        ensure!(mscratch == 0, "reset {i}: mscratch is still {mscratch:#x}");
    }
    // The program may have started between two resets: forget what it printed then.
    uart.clear_rx_buffer()?;
    jtag.resume()?;
    UartConsole::wait_for(uart, r"rv_dm test: working", timeout)?;
    jtag.halt()?;
    jtag.wait_halt(HALT_TIMEOUT)?;
    ensure!(
        read_word(jtag, sym.stop)? == 0,
        "debug_stop is still set after the reset"
    );
    run_to(jtag, sym.round_fn)?;
    jtag.resume()
}

/// TRST_N alone must bring the TAP back to IDCODE. With the wire off, DTMCS stays selected.
fn test_trst(jtag: &mut dyn Jtag, idcode: u32) -> Result<()> {
    const TAP: &str = "riscv.tap";
    const DTMCS: u32 = 0x10;
    let openocd = jtag.as_raw()?;
    openocd.execute("poll off")?;
    openocd.irscan(TAP, DTMCS)?;
    let dtmcs: u32 = openocd.drscan(TAP, 32, 0u32)?;
    ensure!(dtmcs != idcode && dtmcs & 0xf == 1, "DTMCS is {dtmcs:#x}");
    // The adapter's signal and not "adapter assert trst": after that, OpenOCD 0.12 takes the TAP to be
    // in bypass, and stops at an assertion in the next scan.
    for level in [0, 1] {
        let response = openocd.execute(&format!("ftdi set_signal nTRST {level}"))?;
        ensure!(response.is_empty(), "set_signal nTRST: '{response}'");
    }
    // From the reset state to idle, where OpenOCD takes the TAP to be.
    openocd.execute("runtest 4")?;
    let got: u32 = openocd.drscan(TAP, 32, 0u32)?;
    ensure!(
        got == idcode,
        "{got:#x} after TRST_N, not the IDCODE {idcode:#x}: is it connected?"
    );
    Ok(())
}

fn rv_dm_debug_test(opts: &Opts, transport: &TransportWrapper) -> Result<()> {
    let elf = fs::read(&opts.firmware_elf).context("failed to read the ELF file")?;
    let object = object::File::parse(elf.as_ref()).context("failed to parse the ELF file")?;
    let sym = Symbols {
        stop: symbol_addr(&object, "debug_stop")?,
        scratch: symbol_addr(&object, "debug_scratch")?,
        rounds: symbol_addr(&object, "debug_rounds")?,
        wrong: symbol_addr(&object, "debug_wrong")?,
        round_fn: symbol_addr(&object, "debug_round")?,
        steps_fn: symbol_addr(&object, "debug_steps")?,
    };
    let top = transport.top()?;
    let idcode = top.dm_idcode.context("the top has no IDCODE for rv_dm")?;

    let uart = transport.uart("console")?;
    transport.reset(UartRx::Clear)?;
    UartConsole::wait_for(&*uart, r"rv_dm test: working", opts.timeout)?;

    let params = &opts.init.bootstrap.options.jtag_params;
    let mut jtag = params.create(transport)?.connect(JtagTap::RiscvTap)?;
    let jtag_ref = &mut *jtag;
    jtag_ref
        .halt()
        .and_then(|()| jtag_ref.wait_halt(HALT_TIMEOUT))
        .and_then(|()| jtag_ref.read_riscv_reg(&DPC))
        .context("no halt: is the JTAG adapter connected to rv_dm's pads?")?;

    test_breakpoints(jtag_ref, &sym).context("breakpoints")?;
    test_registers(jtag_ref).context("registers")?;
    test_memory(jtag_ref, &sym).context("memory")?;
    test_steps(jtag_ref, &sym).context("single steps")?;
    test_halts(jtag_ref, &sym, opts.halts).context("halts")?;

    // The program's own verdict.
    jtag_ref.write_memory32(sym.stop, &[1])?;
    jtag_ref.resume()?;
    UartConsole::wait_for(&*uart, r"rv_dm test: [0-9]+ rounds, 0 wrong", opts.timeout)?;
    UartConsole::wait_for(&*uart, r"PASS!", opts.timeout)?;

    test_reset(jtag_ref, &*uart, &sym, opts.resets, opts.timeout).context("reset")?;
    test_trst(jtag_ref, idcode).context("TRST_N")?;
    jtag.disconnect()
}

fn main() -> Result<()> {
    let opts = Opts::parse();
    opts.init.init_logging();
    let transport = opts.init.init_target()?;
    execute_test!(rv_dm_debug_test, &opts, &transport);
    Ok(())
}
