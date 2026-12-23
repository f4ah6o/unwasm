// Phase 19 measurement configuration table.
//
// This is the ONLY place that maps a benchmark configuration name to extra
// transpiler arguments and to the CLI counters that prove the rule fired.
// When the parent changes CLI flag names or the final combination, edit this
// table only.
//
// Contract (agreed with lead):
// - The default (no extra args) is the BASE behavior: the 15 legacy SSA rules
//   plus the BASE-default guarded adaptive counted-loop mode. The explicit
//   `all` keyword covers only the 15 legacy SSA rules; loop experiments spell
//   those rules explicitly (`LEGACY15` below) and add only the loop rules
//   under test.
// - Experimental rule names are passed through `--ssa-simplify=<list>`.
//   Unknown names/options make the CLI exit non-zero; the harness records such
//   a configuration as `unsupported` and never as an improvement.
// - `appliedRules` lists the CLI counter keys whose non-zero count proves this
//   configuration's distinguishing rule(s) actually fired. Counters come from
//   the CLI stdout `ssa_simplify=[rule=count,...]` line.
// - `role`: "reference" (the baseline), "control" (diagnostic ON/OFF setting,
//   never treated as an improvement even when it has an effect), or
//   "candidate" (may be reported as `effective`).
const LEGACY15 =
  '--ssa-simplify=r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr'

export const CONFIGS = {
  ref: {
    role: 'reference',
    args: [],
    appliedRules: [],
    description: 'BASE default behavior for the bundled core4+K1-K4 workloads: legacy 15 rules + guarded adaptive loop optimization (general do-while shapes use the single-pass form)',
  },
  'loop-off': {
    role: 'control',
    args: [LEGACY15],
    appliedRules: [],
    description: 'legacy 15 rules only; counted-loop guard/unroll disabled (default OFF candidate rejected by JS K1-K4 measurement)',
  },
  'loop-guard': {
    role: 'candidate',
    args: [LEGACY15 + ',loop-guard'],
    appliedRules: ['loop-guard'],
    description: 'loop-off + loop guard only',
  },
  'loop-unroll2': {
    role: 'candidate',
    args: [LEGACY15 + ',loop-guard,loop-unroll2'],
    appliedRules: ['loop-guard', 'loop-unroll2'],
    description: 'guard + fixed 2x unroll',
  },
  'loop-unroll4': {
    role: 'candidate',
    args: [LEGACY15 + ',loop-guard,loop-unroll4'],
    appliedRules: ['loop-guard', 'loop-unroll4'],
    description: 'guard + fixed 4x unroll',
  },
  'demand-i64': {
    role: 'candidate',
    args: ['--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64'],
    appliedRules: ['demand-i64'],
    description: 'default loop mode + i64 demanded-bits (only the new rule differs from ref)',
  },
  all: {
    role: 'candidate',
    args: ['--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64'],
    appliedRules: ['demand-i64'],
    description: 'adopted set: default guarded adaptive loop mode + opt-in i64 demanded-bits',
  },
}

export const DEFAULT_CONFIG_NAMES = Object.keys(CONFIGS)

export function getConfig(name) {
  if (!Object.prototype.hasOwnProperty.call(CONFIGS, name)) {
    throw new Error(`Unknown config: ${name} (known: ${Object.keys(CONFIGS).join(', ')})`)
  }
  return CONFIGS[name]
}

// Machine-readable dump used by `--list-configs` and tests.
export function describeConfigs() {
  return Object.fromEntries(
    Object.entries(CONFIGS).map(([name, c]) => [
      name,
      { role: c.role, args: [...c.args], appliedRules: [...c.appliedRules], description: c.description },
    ]),
  )
}
