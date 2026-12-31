// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

// Tests failures of `start`, `region`, `stop`, and `failed`, and calls that aren't allowed.

import expect show *
import statemachine show *

import .utils

class Simple extends Machine:
  state -> State?: return event: current

class Resource:
  is-closed := false
  close: is-closed = true

class Owner extends State:
  resource ::= Resource
  constructor: own resource

class Other extends State:

class Outer extends State:

class Inner extends State:
  outer/State
  constructor .outer:

/** Calls lambdas, with itself as the argument. */
class Scripted extends State:
  outer/State?
  on-enter/Lambda
  on-failed/Lambda?
  constructor .on-enter --.on-failed=null --.outer=null:
  enter: on-enter.call this
  failed exception/any -> bool: return on-failed ? (on-failed.call this) : super exception

class BadResource:
  close: throw "CLOSE_FAILED"

class BadOwner extends State:
  constructor: own BadResource

/** Uses the state that contains its region. */
class Late extends State:
  host/State
  timer/Timeout? := null
  results ::= []
  constructor .host:
  leave:
    results.add (catch: host.after --ms=1:: throw "LATE_TIMER")
    results.add (catch: host.run:: throw "LATE_TASK")
    results.add (catch: timer.restart --ms=1)

test-late-additions-of-a-region:
  simple := Simple
  host := Other
  late := Late host
  simple.start host
  simple.event:
    host.region late
    late.timer = host.after --h=1:: null
  with-timeout --ms=1_000: simple.stop
  3.repeat: expect-equals "STATE_CHANGED" late.results[it]
  sleep --ms=5

/** If closing the next state throws, then the machine must still be available for other tasks. */
test-failure-while-dropping:
  simple := Simple
  simple.start Other
  expect-throw "CLOSE_FAILED":
    simple.event:
      simple.current.become BadOwner
      throw "EVENT_FAILED"
  is-done := false
  task --background::
    simple.event: null
    is-done = true
  wait-until: is-done
  expect (simple.state is Other)
  simple.stop

/** An event that takes time, again and again, must not lock out the other tasks. */
test-busy-task-lets-others-in:
  [false, true].do: | is-waiting/bool |
    simple := Simple
    simple.start Other
    is-done := false
    is-ready := false
    task --background::
      while not is-done:
        simple.event:
          sleep --ms=1
          is-ready = true
    if is-waiting: simple.await: is-ready
    else:
      sleep --ms=5
      simple.event: null
    is-done = true
    simple.stop

/** A state belongs to the first machine that gets it. */
test-state-for-two-machines:
  // Also as an outer state.
  [false, true].do: | is-outer/bool |
    first := Simple
    second := Simple
    first.start Other
    second.start Other
    shared := Scripted:: null
    next := : is-outer ? (Child shared) : shared
    first.event:
      first.current.become next.call
      expect-throw "STATE_REUSED": second.event: second.current.become next.call
      expect-throw "STATE_REUSED": second.event: second.current.region next.call
    expect shared.is-active
    expect-identical first shared.machine
    first.stop
    second.stop

class Child extends State:
  outer/State
  constructor .outer:

test-await-with-a-deadline-that-has-passed:
  simple := Simple
  simple.start Other
  past := Time.monotonic-us - 1
  expect (simple.await --deadline=past: true)
  expect-not (simple.await --deadline=past: false)
  // The timeout of the task isn't the deadline.
  expect-throw DEADLINE-EXCEEDED-ERROR:
    with-timeout --ms=10: simple.await --deadline=(Time.monotonic-us + 10_000_000): false
  simple.stop

/** An outer state doesn't keep the inner states that were left. */
test-outer-state-forgets-inner-states:
  simple := Simple
  outer := Scripted:: null
  simple.start (Child outer)
  expect-identical outer outer.sm-claimed-for_
  simple.stop

main:
  test-late-additions-of-a-region
  test-failure-while-dropping
  test-failed-start-closes-resources
  test-failed-region-closes-resources
  test-failed-throws
  test-reuse-in-event
  test-stop-waits
  test-stop-in-enter
  test-no-await-in-change
  test-pending-region
  test-become-in-enter-that-is-repeated
  test-stop-before-failure
  test-same-state-twice
  test-failed-of-task-can-not-await
  test-two-tasks-fail
  test-two-tasks-go-back
  test-timers-stay-in-order
  test-shared-outer-of-rejected-state
  test-failed-in-region
  test-await-with-a-deadline-that-has-passed
  test-outer-state-forgets-inner-states
  test-busy-task-lets-others-in
  test-state-for-two-machines
  print "done"

test-failed-start-closes-resources:
  simple := Simple
  simple.start Other
  owner := Owner
  expect-throw "ALREADY_STARTED": simple.start owner
  expect owner.resource.is-closed

  task:: simple.event: sleep --ms=50
  yield
  owner = Owner
  expect-throw "DEADLINE_EXCEEDED": with-timeout --ms=5: simple.start owner
  expect owner.resource.is-closed
  simple.stop

test-failed-region-closes-resources:
  simple := Simple
  state := Other
  simple.start state
  owner := Owner
  region := state.region owner
  state.become Other
  expect owner.resource.is-closed
  owner = Owner
  expect-throw "STATE_CHANGED": state.region owner
  expect owner.resource.is-closed
  simple.stop

test-failed-throws:
  [
    :: | state | throw "FIRST",
    :: | state | state.region (Scripted:: throw "FIRST"),
  ].do: | code/Lambda |
    simple := Simple
    count := 0
    state := Scripted code --on-failed=:: | state |
      count++
      state.become Other
      throw "SECOND"
    failure := catch: simple.start state
    expect-equals (count == 0 ? "FIRST" : "SECOND") failure
    expect count <= 1
    // The `become` of `failed` doesn't count.
    expect-identical state simple.state
    simple.stop

test-reuse-in-event:
  simple := Simple
  outer := Outer
  simple.start (Inner outer)
  simple.event: simple.current.become Other
  expect-not outer.is-active
  expect-throw "STATE_REUSED": simple.event: simple.current.become (Inner outer)
  second := Simple
  outer = Outer
  second.start (Inner outer)
  expect-throw "OUTER_STATE_OF_OTHER_MACHINE": simple.event: simple.current.become (Inner outer)
  expect simple.state is Other
  // An active outer state is fine.
  second.event: second.current.become (Inner outer)
  expect outer.is-active
  simple.stop
  second.stop

/** A canceled task can stop a machine that is busy. */
test-stop-waits:
  simple := Simple
  owner := Owner
  simple.start owner
  task:: simple.event: sleep --ms=50
  failure := null
  is-done := false
  runner := task::
    try:
      sleep --ms=10_000
    finally:
      failure = catch: simple.stop
      is-done = true
  yield
  runner.cancel
  critical-do: wait-until: is-done
  expect-null failure
  expect owner.resource.is-closed

test-stop-in-enter:
  simple := Simple
  outer := Scripted:: simple.stop
  inner := Inner outer
  simple.start inner
  expect-null simple.state
  expect-not outer.is-active
  expect-not inner.is-active
  simple.start Other
  region := simple.event: simple.current.region Other
  simple.event: region.current.become (Scripted:: simple.stop)
  expect-null simple.state

test-no-await-in-change:
  simple := Simple
  results := []
  simple.start
      Scripted:: | state |
        results.add (catch: state.await: true)
        state.region
            Scripted:: | state | results.add (catch: state.await: true)
        results.add (catch: simple.await: true)
        state.run:: state.await: true; results.add null
  wait-until: results.size == 4
  expect-equals ["ALREADY_CHANGING_STATE", "ALREADY_CHANGING_STATE", "ALREADY_CHANGING_STATE", null] results
  simple.await: true
  simple.stop

/** A failure in one region doesn't stop the changes of the others. */
test-pending-region:
  simple := Simple
  state := Other
  simple.start state
  regions := List 3: state.region Other
  expect-throw "ENTER":
    simple.event:
      regions[0].current.become Owner
      regions[1].current.become (Scripted:: throw "ENTER")
      regions[2].current.become Owner
  simple.event:
    expect regions[0].current is Owner
    expect regions[1].current is Scripted
    expect regions[2].current is Owner
    regions.do: it.current.become Other
  // The event fails: nothing changes, and everything is closed.
  owners := List 3: Owner
  expect-throw "EVENT":
    simple.event:
      3.repeat: regions[it].current.become owners[it]
      throw "EVENT"
  owners.do: expect it.resource.is-closed
  simple.event: regions.do: expect it.current is Other
  simple.stop

/** An `enter` that is called again can still change the state. */
test-become-in-enter-that-is-repeated:
  3.repeat: | failures/int |
    attempts := 0
    simple := Simple
    simple.start
        Scripted:: | state/State |
          state.become Other
          if attempts++ < failures + 1: throw "OUT_OF_MEMORY"
    expect-equals failures + 2 attempts
    expect (simple.event: simple.current is Other)
    simple.stop

  // The same for an outer state.
  attempts := 0
  simple := Simple
  outer := Scripted:: | state/State |
    state.become Other
    if attempts++ == 0: throw "OUT_OF_MEMORY"
  resource := Resource
  inner := Inner outer
  inner.own resource
  simple.start inner
  expect-equals 2 attempts
  expect (simple.event: simple.current is Other)
  expect-not inner.is-active
  expect resource.is-closed
  simple.stop

/** The state that should handle the failure is already left. */
test-stop-before-failure:
  simple := Simple
  is-done := false
  simple.start
      Scripted:: | state/State |
        state.run::
          failure := catch:
            timer/any := state.after --no-background --us=0:: simple.stop; throw "BOOM"
            // Calls it here, since the exception would end the program.
            timers_.remove timer
            timer.fire
          expect-equals "BOOM" failure
          is-done = true
  with-timeout --ms=2_000: while not is-done: sleep --ms=1

/** A state that is already on its way must not be closed. */
test-same-state-twice:
  simple := Simple
  simple.start Other
  resource := Resource
  next := Other
  next.own resource
  simple.event:
    simple.current.become next
    expect-throw "STATE_REUSED": simple.current.become next
  expect next.is-active
  expect-not resource.is-closed
  simple.stop
  expect resource.is-closed

test-failed-of-task-can-not-await:
  failure := null
  simple := Simple
  outer := Awaiting:: failure = it
  simple.start (Inner outer)
  simple.event: outer.run:: throw "BOOM"
  with-timeout --ms=2_000: while not failure: sleep --ms=1
  expect-equals "ALREADY_CHANGING_STATE" failure
  simple.stop

class Awaiting extends State:
  report_/Lambda
  constructor .report_:
  failed exception/any -> bool:
    report_.call (catch: await: true)
    return true

/** The failure of the first task leaves the state. The second one must not end the program. */
test-two-tasks-fail:
  failures := []
  simple := Simple
  outer := Scripted (:: null) --on-failed=:: | state/State |
    failures.add state
    state.become Other
    true
  simple.start
      Scripted --outer=outer:: | state/State |
        2.repeat: state.run:: sleep --ms=5; throw "CONNECTION_RESET"
  wait-until: simple.state is Other
  // The other task fails as well.
  sleep --ms=30
  expect-equals 1 failures.size
  expect (simple.state is Other)
  simple.stop

  // The state is left before the machine could be asked.
  simple = Simple
  simple.start (Scripted:: it.run:: sleep --ms=5; throw "TOO_LATE")
  simple.event:
    sleep --ms=20
    simple.current.become Other
  sleep --ms=5
  expect (simple.state is Other)
  simple.stop

/** The second one is too late, which isn't an error. */
test-two-tasks-go-back:
  simple := Simple
  outer := Outer
  is-ready := false
  inner := Scripted --outer=outer:: | state/State |
    2.repeat: state.run::
      while not is-ready: sleep --ms=1
      state.become outer
    // The change has to wait for this one.
    state.run::
      try:
        sleep --ms=100_000
      finally:
        critical-do: sleep --ms=5
  simple.start inner
  is-ready = true
  wait-until: identical outer simple.state
  simple.stop

test-timers-stay-in-order:
  simple := Simple
  fired := []
  simple.start
      Scripted:: | state/State |
        5.repeat: | i/int | state.after --ms=(i * 3):: fired.add i
  // All timers have to wait.
  simple.event: sleep --ms=40
  wait-until: fired.size == 5
  expect-equals [0, 1, 2, 3, 4] fired
  simple.stop

test-shared-outer-of-rejected-state:
  simple := Simple
  simple.start Other
  outer := Owner
  accepted := Inner outer
  simple.event:
    current := simple.current
    current.become accepted
    expect-throw "ALREADY_CHANGING_STATE": current.become (Inner outer)
    expect-throw "STATE_REUSED": current.become outer
  expect-identical accepted simple.state
  expect-not outer.resource.is-closed
  simple.stop
  expect outer.resource.is-closed

test-failed-in-region:
  simple := Simple
  // If `failed` throws, then its `become` doesn't count.
  outer := Scripted --on-failed=(:: | state/State | state.become Other; throw "SECOND")
      :: null
  simple.start outer
  region := simple.event: outer.region Other
  expect-throw "ALREADY_CHANGING_STATE":
    simple.event:
      region.current.become Other
      simple.stop
  expect-identical outer simple.state
  expect-throw "SECOND": simple.event: region.current.become (Scripted:: throw "FIRST")
  expect-identical outer simple.state
  simple.stop

  simple = Simple
  simple.start
      Scripted
          --on-failed=(:: | state/State | state.become Other; true)
          :: | state/State |
            state.region (Scripted:: it.after --ms=1:: throw "BOOM")
  wait-until: simple.state is Other
  simple.stop
