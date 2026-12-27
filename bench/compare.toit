import system
import statemachine as pkg

used -> int:
  3.repeat: system.process-stats --gc
  return (system.process-stats --gc)[system.STATS-INDEX-ALLOCATED-MEMORY]

monitor MonitorSwitch:
  is-on_ := false
  level_ := 0
  toggle: is-on_ = not is-on_
  set level/int: if is-on_: level_ = level
  get -> int: return is-on_ ? level_ : 0

statemachine Switch:
  toggle -> none:
  set level/int -> none:
  get -> int: return 0
  initial state off:
    toggle: become on
  state on:
    level := 0
    toggle: become off
    set new: level = new
    get: return level

statemachine Waiter:
  kick -> none: become waiting
  initial state waiting:
    after --h=1: throw "UNREACHABLE"

class PkgSwitch extends pkg.Machine:
  constructor: start Off
  toggle -> none: event: state_.toggle
  set level/int -> none: event: state_.set level
  get -> int: return event: state_.get
  state_ -> SwitchState: return current as SwitchState

abstract class SwitchState extends pkg.State:
  abstract toggle -> none
  set level/int -> none:
  get -> int: return 0

class Off extends SwitchState:
  toggle: become On

class On extends SwitchState:
  level := 0
  toggle: become Off
  set new: level = new
  get: return level

class PkgWaiter extends pkg.Machine:
  constructor: start Waiting
  kick -> none: event: (current as Waiting).kick

class Waiting extends pkg.State:
  enter: after --h=1:: throw "UNREACHABLE"
  kick: become Waiting

N ::= 50
M ::= 20000

memory name/string [create]:
  objects := List N
  size := 0
  2.repeat:
    objects.fill null
    before := used
    N.repeat: objects[it] = create.call
    yield
    size = (used - before) / N
  print "memory: $name: $size B"
  return objects

time name/string [block]:
  best := int.MAX
  5.repeat:
    start := Time.monotonic-us
    M.repeat block
    best = min best (Time.monotonic-us - start)
  print "time: $name: $(best * 1000 / M) ns"

main:
  print "architecture $system.architecture"
  memory "monitor": MonitorSwitch
  memory "syntax": Switch
  memory "package": PkgSwitch
  a := memory "syntax, waits with after": Waiter
  b := memory "package, waits with after": PkgWaiter
  monitored := MonitorSwitch
  machine := Switch
  package := PkgSwitch
  monitored.toggle
  machine.toggle
  package.toggle
  time "monitor set": monitored.set it
  time "syntax set": machine.set it
  time "package set": package.set it
  time "monitor toggle": monitored.toggle
  time "syntax toggle": machine.toggle
  time "package toggle": package.toggle
  w := Waiter
  p := PkgWaiter
  time "syntax kick": w.kick
  time "package kick": p.kick
  exit 0
