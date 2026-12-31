// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

// Checks that nothing is lost if the heap is really full for a while.
//
// Not run automatically, since the result also depends on the SDK: its own tasks need memory, too.
// Optionally takes a seed as argument.

import expect show *
import statemachine show *
import system

class Cell:
  next/any
  data/any
  constructor .next .data:

ballast/Cell? := null
is-full := false

/**
Makes the stack of the task larger.

The SDK ends the program if a task starts or ends without any memory. So nothing in here can use
  $State.run.
*/
grow depth/int -> int: return depth == 0 ? 0 : 1 + (grow depth - 1)

/** Uses nearly all the memory, and then releases the given number of small objects. */
fill --free/int -> none:
  used := (system.process-stats --gc)[system.STATS-INDEX-ALLOCATED-MEMORY]
  set-max-heap-size_ used + 2_000 + (random 8_000)
  [4000, 400, 40, 0].do: | size/int |
    catch: while true: ballast = Cell ballast (size == 0 ? null : ByteArray size)
  free.repeat: if ballast: ballast = ballast.next
  is-full = true

release:
  ballast = null
  is-full = false
  set-max-heap-size_ 0

class Resource:
  closed/int := 0
  close: closed++

class Simple extends Machine:

class Outer extends State:
  constructor resource/Resource: own resource

class Inner extends State:
  outer/Outer
  constructor .outer resource/Resource: own resource
  enter:
    after --h=1:: null
    region (Outer Resource)
    after --s=(1 + (random 100)):: null
  failed exception/any -> bool: return true

/** Releases the memory after a few milliseconds, while the other task needs it. */
release-later:
  if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
  grow 200
  while true:
    // Never sleeps: without memory, the SDK can't always wake a task.
    while not ballast or not is-full: catch: yield
    end := Time.monotonic-us + 3_000
    while Time.monotonic-us < end: sm-let-others-run_
    // The other task might have released it, and started again.
    if is-full and ballast: release

main args:
  set-random-seed (args.is-empty ? "full-heap" : args[0])
  grow 200
  // The task for the timers must already exist.
  keeper := Simple
  keeper.start (Inner (Outer Resource) Resource)
  releaser := task --background:: release-later
  sleep --ms=1
  with-timeout --ms=60_000:
    150.repeat: test-stop
    150.repeat: test-change
    test-discard
  releaser.cancel
  keeper.stop
  print "done"

test-stop:
  simple := Simple
  resources := List 2: Resource
  simple.start (Inner (Outer resources[0]) resources[1])
  fill --free=(random 200)
  failure := catch: simple.stop
  release
  // If there wasn't enough memory for the call, then it works now.
  if failure: simple.stop
  expect-null simple.sm-state_
  resources.do: expect-equals 1 it.closed

test-change:
  simple := Simple
  resources := List 4: Resource
  simple.start (Inner (Outer resources[0]) resources[1])
  next := Inner (Outer resources[2]) resources[3]
  fill --free=(random 200)
  failure := catch: simple.event: simple.current.become next
  release
  if not failure: expect next.is-active
  simple.stop
  resources[..2].do: expect-equals 1 it.closed
  // Either entered and left, or never accepted.
  expect-equals resources[2].closed resources[3].closed
  if not failure: expect-equals 1 resources[2].closed

/** The machine doesn't accept the state, and must close what it owns. */
test-discard:
  simple := Simple
  simple.start (Outer Resource)
  lost := 0
  300.repeat:
    resource := Resource
    state := Outer resource
    fill --free=(random 200)
    failure := catch: simple.start state
    release
    expect failure != null
    if resource.closed == 0:
      // Then not even the call was possible, and can be repeated.
      expect-not-equals "ALREADY_STARTED" failure
      lost++
      expect-throw "ALREADY_STARTED": simple.start state
    expect-equals 1 resource.closed
  simple.stop
  print "$lost calls failed"
