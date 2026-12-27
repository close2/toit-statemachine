// Tests states that contain a second state machine.

import expect show *
import statemachine show *

import .utils

log := []

expect-log expected/List:
  expect-equals expected log
  log.clear

class Link extends Machine:
  constructor: start Down

  up -> none: event: current.become Up
  down -> none: event: current.become Down
  send -> none: event: up_.answers-state.send
  fail-after-send -> none:
    event:
      up_.answers-state.send
      throw "FAILED"
  send-and-down -> none:
    event:
      up_.answers-state.send
      current.become Down
  toggle-both -> none:
    event:
      up_.answers-state.send
      (current as UpState).toggle
  is-pending -> bool: return event: up_.answers.current is Pending
  is-busy -> bool: return event: current is Busy
  back-to-up -> none: event: current.become up_

  up_ -> Up:
    state := current
    if state is Up: return state as Up
    return state.outer as Up

class Down extends State:

class Up extends State:
  answers/Region? := null
  enter:
    log.add "enter up"
    answers = region Idle
  leave: log.add "leave up"
  answers-state -> AnswerState: return answers.current as AnswerState
  toggle: become (Busy this)

abstract class UpState extends State:
  outer/Up
  constructor .outer:
  abstract toggle -> none

class Busy extends UpState:
  constructor outer/Up: super outer
  enter: log.add "enter busy"
  leave: log.add "leave busy"
  toggle: become (Free outer)

class Free extends UpState:
  constructor outer/Up: super outer
  enter: log.add "enter free"
  leave: log.add "leave free"
  toggle: become (Busy outer)

abstract class AnswerState extends State:
  abstract send -> none

class Idle extends AnswerState:
  enter: log.add "enter idle"
  send: become Pending

class Pending extends AnswerState:
  enter:
    log.add "enter pending"
    expect machine is Link
    after --ms=300:: become Idle
  leave: log.add "leave pending"
  send:

/** The region has a cleanup that fails, and one that waits. */
class BadRegion extends State:
  enter:
    region BadLeave
    region WithTask
  leave: log.add "leave outer"

class BadLeave extends State:
  leave: throw "BAD_LEAVE"

class WithTask extends State:
  enter:
    run::
      try:
        sleep --ms=10_000
      finally:
        critical-do: sleep --ms=5
        log.add "task done: $(catch: machine)"
  leave: log.add "leave with-task"

class Simple extends Machine:

main:
  link := Link
  expect-throw "AS_CHECK_FAILED": link.send

  link.up
  expect-log ["enter up", "enter idle"]
  expect-not link.is-pending

  // The region changes on its own.
  link.send
  expect link.is-pending
  expect-log ["enter pending"]
  // Its timer runs, while the machine changes its state.
  link.event: (link.up_).toggle
  expect link.is-busy
  expect link.is-pending
  wait-until: not link.is-pending
  expect link.is-busy
  expect-log ["enter busy", "leave pending", "enter idle"]

  // Both change in the same event.
  link.toggle-both
  expect-log ["leave busy", "enter free", "enter pending"]

  // Back to the outer state. The region doesn't notice.
  link.back-to-up
  expect-log ["leave free"]
  expect link.is-pending
  expect-throw "STATE_REUSED": link.back-to-up
  // The machine can still change its state.
  link.event: link.up_.toggle
  expect-log ["enter busy"]

  // An event that throws changes nothing.
  wait-until: not link.is-pending
  log.clear
  expect-throw "FAILED": link.fail-after-send
  expect-not link.is-pending
  expect-log []

  // The state with the region is left in the same event: the change of the region
  //   doesn't count.
  link.send-and-down
  expect-log ["leave busy", "leave up"]

  // A pending region is left before its outer state, and its timer doesn't run.
  link.up
  link.send
  log.clear
  link.down
  expect-log ["leave pending", "leave up"]
  sleep --ms=350
  expect-log []

  link.stop
  expect-throw "NOT_IN_EVENT":
    link.start Up
    link.up_.answers.current
  link.stop
  log.clear

  // Everything is left, even if one of the regions fails.
  simple := Simple
  simple.start BadRegion
  yield
  expect-throw "BAD_LEAVE": simple.stop
  expect-log ["task done: null", "leave with-task", "leave outer"]
  expect-null (simple.event: simple.current)
  print "done"
