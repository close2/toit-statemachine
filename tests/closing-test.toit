import expect show *
import statemachine show *

import .utils

log := []

class Link:
  name/string
  constructor .name:
  close: log.add "close $name"

class Modem extends Machine:
  constructor: start Off
  connect delay/int -> none: event: state_.connect delay
  disconnect -> none: event: state_.disconnect
  /** An event that takes time. */
  slow-disconnect -> none:
    event:
      sleep --ms=300
      state_.disconnect
  open-and-fail -> none: event: state_.open-and-fail
  is-online -> bool: return event: current is Online
  state_ -> ModemState: return current as ModemState

abstract class ModemState extends State:
  connect delay/int -> none: throw "NOT_ALLOWED"
  disconnect -> none: become Off
  open-and-fail -> none:
    become (Online (Link "c"))
    throw "FAILED"

class Off extends ModemState:
  connect delay: become (Connecting delay)

class Connecting extends ModemState:
  delay/int
  constructor .delay:
  enter:
    run::
      try:
        sleep --ms=delay
        // From here on, the next state owns the link.
        become (Online (Link "a"))
      finally:
        // Cleanup that calls the machine must not block.
        log.add "run done: $(catch: (machine as Modem).is-online)"
  leave: log.add "leave connecting"

class Online extends ModemState:
  link/Link
  constructor .link:
    own link
  enter:
    own (Link "b")
    if link.name == "bad": throw "BAD_ENTER"
  leave: log.add "leave online"

expect-log expected/List:
  expect-equals expected log
  log.clear

main:
  modem := Modem

  // The normal case: the link is closed after `leave`.
  modem.connect 10
  wait-until: modem.is-online
  yield
  expect-log ["leave connecting", "run done: STATE_CHANGED"]
  modem.disconnect
  expect-log ["leave online", "close b", "close a"]

  // Another event is faster, while the task waits for the machine with the link
  //   in its hand.
  modem.connect 10
  modem.slow-disconnect
  expect-not modem.is-online
  expect-log ["close a", "run done: STATE_CHANGED", "leave connecting"]

  // The event throws after `become`.
  expect-throw "FAILED": modem.open-and-fail
  expect-log ["close c"]

  // A state that was left can't own anything anymore.
  modem.connect 10_000
  connecting := modem.event: modem.current
  modem.disconnect
  expect-throw "STATE_CHANGED": connecting.own (Link "late")
  // The task had not started yet, so its code never runs.
  expect-log ["leave connecting", "close late"]

  // A failing `enter`: the machine is in the state, and leaves it normally.
  expect-throw "BAD_ENTER": modem.event: modem.state_.become (Online (Link "bad"))
  expect modem.is-online
  modem.stop
  expect-log ["leave online", "close b", "close bad"]
  print "done"
