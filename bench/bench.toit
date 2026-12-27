// Compares small state machines with a class and a monitor that do the same.

import statemachine show *
import system

N ::= 50
M ::= 20_000

class PlainSwitch:
  is-on_ := false
  level_ := 0
  toggle: is-on_ = not is-on_
  set level/int: if is-on_: level_ = level

monitor MonitorSwitch:
  is-on_ := false
  level_ := 0
  toggle: is-on_ = not is-on_
  set level/int: if is-on_: level_ = level

class Switch extends Machine:
  constructor: start Off
  toggle -> none: event: state_.toggle
  set level/int -> none: event: state_.set level
  state_ -> SwitchState: return current as SwitchState

abstract class SwitchState extends State:
  abstract toggle -> none
  set level/int -> none:

class Off extends SwitchState:
  toggle: become On

class On extends SwitchState:
  level := 0
  toggle: become Off
  set new: level = new

class Waiter extends Machine:
  constructor: start Waiting
  kick -> none: event: current.become Waiting

class Waiting extends State:
  enter: after --h=1:: unreachable

class Runner extends Machine:
  constructor: start Running
  kick -> none: event: current.become Running

class Running extends State:
  enter: run:: sleep (Duration --h=1)

used -> int:
  3.repeat: system.process-stats --gc
  return (system.process-stats --gc)[system.STATS-INDEX-ALLOCATED-MEMORY]

memory name/string [create] -> none:
  objects := List N
  size := 0
  2.repeat:
    objects.fill null
    before := used
    N.repeat: objects[it] = create.call
    yield
    size = (used - before) / N
  print "memory: $name: $size B"

time name/string --count/int=M [block] -> none:
  best := int.MAX
  5.repeat:
    start := Time.monotonic-us
    count.repeat block
    best = min best (Time.monotonic-us - start)
  print "time: $name: $(best * 1000 / count) ns"

main:
  print "$system.architecture, $system.app-sdk-version"
  memory "class": PlainSwitch
  memory "monitor": MonitorSwitch
  memory "machine": Switch
  memory "machine with 'after'": Waiter
  memory "machine with 'run'": Runner

  plain := PlainSwitch
  monitored := MonitorSwitch
  machine := Switch
  plain.toggle
  monitored.toggle
  machine.toggle
  time "class, call": plain.set it
  time "monitor, call": monitored.set it
  time "machine, call": machine.set it
  time "class, change": plain.toggle
  time "monitor, change": monitored.toggle
  time "machine, change": machine.toggle
  waiter := Waiter
  time "machine with 'after', change": waiter.kick
  waiter.stop
  runner := Runner
  time "machine with 'run', change" --count=1_000: runner.kick
  // The tasks and timers of the other machines still run.
  exit 0
