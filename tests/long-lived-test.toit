import expect show *
import statemachine show *

import .utils

class Counter extends Machine:
  count := 0
  constructor: start Counting
  timers -> List: return event: (current as Counting).timers
  links -> int: return event: (current as Counting).links
  finish -> none: event: current.become Done
  race -> Racing:
    racing := Racing
    event: current.become racing
    event: current.become Done
    return racing
  is-done -> bool: return event: current is Done

class Counting extends State:
  timers := []
  enter:
    20.repeat: timers.add (after --ms=it:: (machine as Counter).count++)
    timers.add (after --ms=500:: throw "CANCELED_TIMER_FIRED")
    5.repeat: run:: (machine as Counter).count += 100
  /** The number of timers and tasks that the state still refers to. */
  links -> int:
    result := 0
    for resource := sm-resources_; resource; resource = resource.sm-next_: result++
    return result

/** Its task wants to change the state, but is too late. */
class Racing extends State:
  has-run := false
  enter: run::
    has-run = true
    become Counting

class Done extends State:

main:
  counter := Counter
  expect-equals 26 counter.links
  counter.timers.last.cancel
  counter.timers.last.cancel
  expect-equals 25 counter.links
  wait-until: counter.count == 520
  // Timers and tasks that are done are forgotten.
  expect-equals 0 counter.links
  counter.timers.do: it.cancel
  counter.finish
  // The state is left before its task started: the task just ends.
  racing := counter.race
  sleep --ms=600
  expect-not racing.has-run
  expect counter.is-done
  print "done"
