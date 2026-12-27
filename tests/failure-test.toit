// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

// Tests `failed`, `await --deadline`, and what happens without memory.

import expect show *
import statemachine show *

import .utils

class Simple extends Machine:
  state -> State?: return event: current

class Resource:
  is-closed := false
  close: is-closed = true

class Failed extends State:
  exception/any
  constructor .exception:

/** Handles the failures of its inner states. */
class Outer extends State:
  failed exception/any -> bool:
    become (Failed exception)
    return true

class Working extends State:
  outer/State?
  on-enter/Lambda
  constructor .outer .on-enter:
  enter: on-enter.call this

class Other extends State:

main:
  test-failed:: | state/State | throw "ENTER"
  test-failed:: | state/State | state.run:: throw "ENTER"
  test-failed:: | state/State | state.after --ms=1:: throw "ENTER"
  test-failed-become-does-not-count
  test-unhandled
  test-await-deadline
  test-enter-again
  test-enter-gives-up-other-failures
  test-timer-again
  print "done"

test-failed code/Lambda:
  simple := Simple
  simple.start (Working Outer code)
  wait-until: simple.state is Failed
  expect-equals "ENTER" (simple.state as Failed).exception
  simple.stop

test-failed-become-does-not-count:
  simple := Simple
  simple.start
      Working Outer:: | state/State |
        state.become Other
        throw "ENTER"
  expect simple.state is Failed
  simple.stop

test-unhandled:
  simple := Simple
  working := Working null:: throw "ENTER"
  expect-throw "ENTER": simple.start working
  // The machine still works.
  expect-identical working simple.state
  working.become Other
  expect simple.state is Other
  simple.stop

test-await-deadline:
  simple := Simple
  simple.start Other
  expect-not (simple.await --deadline=(Time.monotonic-us + 5_000): false)
  expect (simple.await --deadline=(Time.monotonic-us + 5_000): true)
  // Every value but null and false counts.
  expect (simple.await --deadline=null: "yes")
  state := simple.state
  expect-not (state.await --deadline=(Time.monotonic-us + 5_000): false)
  simple.stop

/** If there isn't enough memory, then `enter` is called again, and nothing is left of the first attempt. */
test-enter-again:
  simple := Simple
  resources := []
  runs := 0
  timers := 0
  given := Resource
  simple.start
      Given given:: | state/State |
        resources.add (state.own Resource)
        state.run:: runs++
        state.after --ms=1:: timers++
        if resources.size < 3: throw "OUT_OF_MEMORY"
  expect-equals 3 resources.size
  expect resources[0].is-closed
  expect resources[1].is-closed
  expect-not resources[2].is-closed
  expect-not given.is-closed
  wait-until: timers > 0
  sleep --ms=10
  expect-equals 1 runs
  expect-equals 1 timers
  simple.stop
  expect resources[2].is-closed
  expect given.is-closed

class Given extends Working:
  constructor resource/Resource on-enter/Lambda:
    super null on-enter
    own resource

test-enter-gives-up-other-failures:
  simple := Simple
  count := 0
  simple.start
      Working Outer::
        count++
        throw "OTHER"
  expect-equals 1 count
  simple.stop

test-timer-again:
  simple := Simple
  count := 0
  simple.start
      Working null:: | state/State |
        state.after --ms=1::
          if ++count < 3: throw "OUT_OF_MEMORY"
          state.become Other
  wait-until: simple.state is Other
  expect-equals 3 count
  simple.stop
