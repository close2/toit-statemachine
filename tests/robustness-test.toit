// Tests timers that are restarted, and what happens at bad moments.

import expect show *
import monitor
import statemachine show *

import .utils

class Simple extends Machine:

class Resource:
  is-closed := false
  close: is-closed = true

class Timers extends State:
  count := 0
  timer/Timeout? := null
  enter: timer = after --ms=1_000:: count++

class Other extends State:

class SlowEnter extends State:
  steps := []
  enter:
    sleep --ms=30
    steps.add "slept"
    steps.add (catch: with-timeout --ms=5: sleep --ms=1_000)
    after --ms=10:: steps.add "timer"

class Owner extends State:
  resource/Resource
  constructor .resource: own resource

class LeaveAdds extends State:
  results := []
  late := Resource
  timer/Timeout? := null
  enter: timer = after --h=1:: unreachable
  leave:
    results.add (catch: after --ms=1:: unreachable)
    results.add (catch: run:: unreachable)
    results.add (catch: region Other)
    results.add (catch: timer.restart --ms=1)
    results.add (catch: own late)

class CleanupAdds extends State:
  results := []
  late := Resource
  enter:
    timer := after --h=1:: unreachable
    run::
      try:
        sleep --ms=1_000
      finally:
        results.add (catch: after --ms=1:: unreachable)
        results.add (catch: timer.restart --ms=1)
        results.add (catch: own late)

class Outer extends State:

class Inner extends State:
  outer/State
  constructor .outer:

main:
  test-restart
  test-timer-waits
  test-slow-enter
  test-release
  test-late-additions
  test-reuse
  test-stop-in-canceled-task
  test-no-yield
  test-many-timers
  print "done"

test-restart:
  simple := Simple
  state := Timers
  simple.start state
  expect state.timer.is-active
  3.repeat:
    sleep --ms=10
    state.timer.restart --ms=1_000
  expect-equals 0 state.count
  state.timer.restart --ms=30
  wait-until: state.count == 1
  expect-not state.timer.is-active
  // A timer that is done or canceled can be started again.
  state.timer.restart --ms=1
  wait-until: state.count == 2
  state.timer.restart --ms=1
  state.timer.cancel
  sleep --ms=30
  expect-equals 2 state.count
  state.timer.restart --ms=1
  wait-until: state.count == 3
  expect-null state.sm-resources_
  simple.stop
  expect-throw "STATE_CHANGED": state.timer.restart --ms=1

/** The timer is due, but its code has to wait for an event that changes the timer. */
test-timer-waits:
  simple := Simple
  state := Timers
  simple.start state
  state.timer.restart --ms=1
  simple.event:
    sleep --ms=60
    expect state.timer.is-active
    state.timer.cancel
  sleep --ms=20
  expect-equals 0 state.count
  state.timer.restart --ms=1
  simple.event:
    sleep --ms=30
    state.timer.restart --ms=1_000
  sleep --ms=10
  expect-equals 0 state.count
  wait-until: state.count == 1
  simple.stop

/** A timeout doesn't interrupt `enter`. */
test-slow-enter:
  simple := Simple
  state := SlowEnter
  catch: with-timeout --ms=10: simple.start state
  expect state.is-active
  wait-until: state.steps.size == 3
  expect-equals ["slept", "DEADLINE_EXCEEDED", "timer"] state.steps
  simple.stop

test-release:
  simple := Simple
  resource := Resource
  first := Owner resource
  simple.start first
  second := Owner (first.release resource)
  first.become second
  expect second.is-active
  expect-not resource.is-closed
  expect-throw "NOT_OWNER": second.release Resource
  simple.stop
  expect resource.is-closed

test-late-additions:
  simple := Simple
  state := LeaveAdds
  simple.start state
  simple.stop
  5.repeat: expect-equals "STATE_CHANGED" state.results[it]
  expect state.late.is-closed

  state2 := CleanupAdds
  simple.start state2
  yield
  simple.stop
  expect-equals ["STATE_CHANGED", "STATE_CHANGED", null] state2.results
  expect state2.late.is-closed

test-reuse:
  simple := Simple
  outer := Outer
  simple.start (Inner outer)
  other := Simple
  expect-throw "OUTER_STATE_OF_OTHER_MACHINE": other.start (Inner outer)
  state := simple.event: simple.current
  expect-throw "STATE_REUSED": state.become state
  state.become outer
  expect outer.is-active
  expect-not state.is-active
  expect-throw "STATE_REUSED": outer.become state
  outer.become Other
  current/State := simple.event: simple.current
  expect-throw "STATE_REUSED": current.become (Inner outer)
  simple.stop

test-stop-in-canceled-task:
  simple := Simple
  resource := Resource
  simple.start (Owner resource)
  runner := task::
    try:
      sleep --ms=1_000
    finally:
      simple.stop
  yield
  runner.cancel
  sleep --ms=10
  expect resource.is-closed

/** An event without contention doesn't let other tasks run. */
test-no-yield:
  simple := Simple
  simple.start Other
  ran := false
  task:: ran = true
  100.repeat: simple.event: null
  (simple.event: simple.current).become Timers
  expect-not ran
  simple.stop

/** Many timers of different machines, in random order. */
test-many-timers:
  fired := []
  machines := []
  random-seed := [70, 30, 90, 10, 50, 100, 20, 80, 40, 60]
  random-seed.do: | ms/int |
    simple := Simple
    state := Marker ms fired
    simple.start state
    machines.add simple
  // Without the first and the last one, and with a new first one.
  machines[3].stop
  machines[5].stop
  earliest := Simple
  earliest.start (Marker 1 fired)
  wait-until: fired.size == 9
  expect-equals [1, 20, 30, 40, 50, 60, 70, 80, 90] fired

class Marker extends State:
  ms/int
  fired/List
  constructor .ms .fired:
  enter: after --ms=(ms * 10):: fired.add ms
