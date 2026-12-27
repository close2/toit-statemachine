import expect show *
import monitor
import statemachine show *

log := []

class Modem extends Machine:
  attempts := 0
  constructor: start Off

  connect -> none: event: state_.connect
  disconnect -> none: event: state_.disconnect
  on-data data/string -> none: event: state_.on-data data
  name -> string: return event: state_.name
  fail -> none: event: state_.fail
  wait-online -> none: await: current is InOnline

  state_ -> ModemState: return current as ModemState

abstract class ModemState extends State:
  constructor --outer/State?=null: super --outer=outer
  modem -> Modem: return machine as Modem
  abstract name -> string
  connect -> none: throw "NOT_ALLOWED"
  disconnect -> none: become Off
  on-data data/string -> none:
  fail -> none:
    become Off
    throw "FAILED"

class Off extends ModemState:
  name: return "off"
  enter: log.add "enter off"
  leave: log.add "leave off"
  connect: become (Connecting 1)
  disconnect:

class Connecting extends ModemState:
  attempt/int
  constructor .attempt:
  name: return "connecting $attempt"
  enter:
    log.add "enter connecting $attempt"
    modem.attempts++
    if attempt == 1:
      // Changes the state directly.
      become (Connecting 2)
      return
    run::
      try:
        sleep --ms=20
        become (Idle (Online "link"))
      finally:
        log.add "run done"
    after --s=10:: throw "UNREACHABLE"
  leave: log.add "leave connecting $attempt"

/** The outer state of $Idle and $Busy. */
class Online extends State:
  link/string
  constructor .link:
  enter: log.add "enter online"
  leave: log.add "leave online"

abstract class InOnline extends ModemState:
  online/Online
  constructor .online: super --outer=online

class Idle extends InOnline:
  constructor online/Online: super online
  name: return "idle on $online.link"
  enter: log.add "enter idle"
  leave: log.add "leave idle"
  on-data data: become (Busy online data)

class Busy extends InOnline:
  data/string
  constructor online/Online .data: super online
  name: return "busy with $data"
  enter:
    log.add "enter busy"
    after --ms=30:: become (Idle online)
    after --ms=10:: log.add "tick"
  leave:
    log.add "leave busy"
    if data == "bad": throw "BAD_LEAVE"

expect-log expected/List:
  expect-equals expected log
  log.clear

main:
  modem := Modem
  expect-equals "off" modem.name
  expect-log ["enter off"]
  modem.disconnect
  expect-log []

  // `become` in `enter`, a task and an outer state.
  modem.connect
  expect-equals "connecting 2" modem.name
  expect-equals 2 modem.attempts
  expect-log ["leave off", "enter connecting 1", "leave connecting 1", "enter connecting 2"]
  expect-throw "NOT_ALLOWED": modem.connect
  with-timeout --ms=2_000: modem.wait-online
  expect-equals "idle on link" modem.name
  // The task is canceled when it is done with its own event.
  yield
  expect-log ["leave connecting 2", "enter online", "enter idle", "run done"]

  // Inner states don't leave the outer state. Timers.
  modem.on-data "x"
  expect-equals "busy with x" modem.name
  sleep --ms=100
  expect-equals "idle on link" modem.name
  expect-log ["leave idle", "enter busy", "tick", "leave busy", "enter idle"]

  // An event that throws doesn't change the state.
  expect-throw "FAILED": modem.fail
  expect-equals "idle on link" modem.name
  expect-log []

  // A failing `leave` completes the change. Timers of a state that is left don't run.
  modem.on-data "bad"
  expect-throw "BAD_LEAVE": modem.disconnect
  expect-equals "off" modem.name
  sleep --ms=50
  expect-log ["leave idle", "enter busy", "leave busy", "leave online", "enter off"]

  // A state that was left can't change the state.
  modem.connect
  connecting := modem.event: modem.current as Connecting
  modem.disconnect
  expect-throw "STATE_CHANGED": connecting.become Off
  expect-not connecting.is-active
  yield
  // The task of the state had not started yet, so its code never runs.
  expect-log ["leave off", "enter connecting 1", "leave connecting 1", "enter connecting 2",
      "leave connecting 2", "enter off"]

  // Events of several tasks don't overlap.
  modem.connect
  done := monitor.Semaphore
  10.repeat:
    task::
      20.repeat: modem.on-data "$it"; modem.name; yield
      done.up
  10.repeat: done.down
  modem.disconnect
  log.clear

  // Await in a state.
  modem.connect
  state := modem.event: modem.current
  task:: sleep --ms=10; modem.disconnect
  expect-throw "STATE_CHANGED": state.await: false
  log.clear

  modem.stop
  expect-null (modem.event: modem.current)
  expect-throw "NOT_IN_EVENT": modem.current
  expect-log ["leave off"]
  modem.start Off
  expect-equals "off" modem.name
  modem.stop
  print "done"
