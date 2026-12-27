import statemachine as pkg

class PkgSwitch extends pkg.Machine:
  constructor: start Off
  toggle -> none: event: state_.toggle
  state_ -> SwitchState: return current as SwitchState

abstract class SwitchState extends pkg.State:
  abstract toggle -> none

class Off extends SwitchState:
  toggle: become On

class On extends SwitchState:
  level := 0
  toggle: become Off

main:
  s := PkgSwitch
  Profiler.install false
  Profiler.do: 2_000_000.repeat: s.toggle
  Profiler.report "toggle"
  Profiler.uninstall
