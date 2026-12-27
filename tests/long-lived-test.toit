import expect show *
import statemachine show *

class Counter extends Machine:
  count := 0
  constructor: start Counting
  timers -> List: return event: (current as Counting).timers
  links -> int: return event: (current as Counting).links
  finish -> none: event: current.become Done
  race -> none:
    event:
      current.become Racing
    event:
      current.become Done
  is-done -> bool: return event: current is Done

class Counting extends State:
  timers := []
  enter:
    20.repeat: timers.add (after --ms=it:: (machine as Counter).count++)
    timers.add (after --ms=50:: throw "CANCELED_TIMER_FIRED")
    5.repeat: run:: (machine as Counter).count += 100
  /** The number of timers and tasks that the state still refers to. */
  links -> int:
    result := 0
    for resource := sm-resources_; resource; resource = resource.sm-next_: result++
    return result

/** Its task wants to change the state, but is too late. */
class Racing extends State:
  enter: run:: become Counting

class Done extends State:

main:
  counter := Counter
  expect-equals 26 counter.links
  counter.timers.last.cancel
  counter.timers.last.cancel
  expect-equals 25 counter.links
  sleep --ms=100
  expect-equals 520 counter.count
  // Timers and tasks that are done are forgotten.
  expect-equals 0 counter.links
  counter.timers.do: it.cancel
  counter.finish
  // The state is left before its task started: the task just ends.
  counter.race
  sleep --ms=20
  expect counter.is-done
  print "done"
