// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

import monitor

/**
State machines with a class for each state.

A machine extends $Machine, and each of its states extends $State. The fields of
  a state only exist while the machine is in it, and a state can't be entered
  without the arguments of its constructor.

# Example
```
class Door extends Machine:
  constructor: start Closed

  open -> none: event: state_.open
  close -> none: event: state_.close
  is-open -> bool: return event: state_.is-open

  state_ -> DoorState: return current as DoorState

abstract class DoorState extends State:
  open -> none: throw "NOT_ALLOWED"
  close -> none:
  abstract is-open -> bool

class Closed extends DoorState:
  is-open: return false
  open: become (Opened Time.now)

class Opened extends DoorState:
  since/Time
  constructor .since:
  is-open: return true
  enter: after --s=30:: become Closed
  close: become Closed
```
*/

/**
A state machine.

The machine handles one event at a time. Every method that uses the current
  state must do so in $event.
*/
abstract class Machine:
  sm-gate_/Gate_ ::= Gate_
  sm-owner_/Task? := null
  sm-state_/State? := null
  sm-next_/State? := null
  sm-is-changing_/bool := false

  /**
  The current state, or null if the machine isn't started or is stopped.

  If the state has outer states, this is the innermost one.
  */
  current -> State?: return sm-state_

  /** Enters the $initial state. */
  start initial/State -> none:
    event:
      if sm-state_: throw "ALREADY_STARTED"
      sm-become_ initial

  /**
  Leaves all states.

  The machine can be started again.
  */
  stop -> none:
    event:
      if sm-next_ or sm-is-changing_: throw "ALREADY_CHANGING_STATE"
      sm-change_: sm-leave-until_ null

  /**
  Calls the $block as an event.

  Other tasks that call this method wait until the event is done. A call from
    inside of an event belongs to that event.
  If the event called $State.become, then the state changes when the block
    is done. If the block throws, the state doesn't change.
  */
  event [block] -> any:
    self := Task.current
    if identical sm-owner_ self: return block.call
    return sm-gate_.do:
      sm-owner_ = self
      result := null
      try:
        try:
          result = block.call
        finally: | is-exception _ |
          if is-exception: sm-next_ = null
          else if sm-next_: sm-change_: sm-enter-next_
      finally:
        sm-owner_ = null
      result

  /**
  Waits until the $condition is true.

  The machine handles other events in the meantime.
  The $condition may call methods of the machine, but must not change the state.
  */
  await [condition] -> none:
    sm-await_ null condition

  sm-await_ state/State? [condition] -> none:
    event:
      if sm-next_ or sm-is-changing_: throw "ALREADY_CHANGING_STATE"
      self := Task.current
      try:
        sm-gate_.await:
          // The condition may call methods of the machine.
          sm-owner_ = self
          result := (not state or state.is-active) ? condition.call : true
          sm-owner_ = null
          result
      finally:
        sm-owner_ = self
      if state and not state.is-active: throw "STATE_CHANGED"

  sm-become_ next/State -> none:
    if sm-next_ or sm-is-changing_: throw "ALREADY_CHANGING_STATE"
    if next.sm-machine_: throw "ALREADY_ACTIVE"
    sm-next_ = next

  sm-change_ [block] -> none:
    sm-is-changing_ = true
    try:
      block.call
    finally:
      sm-is-changing_ = false
      // Only set if an `enter` or `leave` failed.
      sm-next_ = null

  sm-enter-next_ -> none:
    while next := sm-next_:
      // Find the outer state that stays active.
      outer := next.outer
      common := outer
      while common and not common.is-active: common = common.outer
      // If a `leave` throws, the change is still completed.
      try:
        sm-leave-until_ common
      finally:
        sm-next_ = null
        // A `become` in `enter` is allowed.
        sm-is-changing_ = false
        try:
          sm-enter-from_ next common
        finally:
          sm-is-changing_ = true

  sm-leave-until_ common/State? -> none:
    state := sm-state_
    if identical state common: return
    try:
      state.sm-leave_
    finally:
      sm-state_ = state.outer
      sm-leave-until_ common

  /** Enters the outer states of the $state that aren't active, then the state. */
  sm-enter-from_ state/State common/State? -> none:
    outer := state.outer
    if not identical outer common: sm-enter-from_ outer common
    // An `enter` of an outer state changed the state.
    if sm-next_: return
    sm-state_ = state
    state.sm-enter_ this

/**
A state of a $Machine.

A state can be inside of an $outer state. A change between states that have
  the same outer state object neither leaves the outer state nor touches
  its fields.
*/
abstract class State:
  /** The state that contains this state, if any. */
  outer/State?
  sm-machine_/Machine? := null
  sm-resources_/Resource_? := null

  constructor --.outer=null:

  /**
  The machine of this state.

  Throws if the state isn't active.
  */
  machine -> Machine:
    if not sm-machine_: throw "STATE_CHANGED"
    return sm-machine_

  /** Whether the machine is in this state. */
  is-active -> bool: return sm-machine_ != null

  /** Called when the state is entered. Outer states are entered first. */
  enter -> none:

  /**
  Called when the state is left, however that happens. Inner states are
    left first.

  Isn't interrupted by timeouts or cancelation. The tasks and timers of the
    state are already stopped.
  */
  leave -> none:

  /**
  Changes the state to $next, when the current event is done.

  Throws "STATE_CHANGED" if this state was left in the meantime. The caller
    then still owns what it wanted to pass to the $next state.
  */
  become next/State -> none:
    machine.event:
      if not sm-machine_: throw "STATE_CHANGED"
      sm-machine_.sm-become_ next

  /**
  Runs the $code in a task that is canceled when this state is left.

  Typically called in $enter. An uncaught exception in the $code ends the
    program, as in every task.
  */
  run code/Lambda -> none:
    machine  // Must be active.
    run := Run_ sm-resources_
    sm-resources_ = run
    run.task_ = task:: code.call

  /**
  Calls the $code as an event after the given time, unless this state was left
    before.

  Typically called in $enter. Doesn't need a task while it waits.
  */
  after --h/int=0 --m/int=0 --s/int=0 --ms/int=0 --us/int=0 code/Lambda -> none:
    machine  // Must be active.
    us += ((h * 60 + m) * 60 + s) * 1_000_000 + ms * 1_000
    timer := Timer_ this code (Time.monotonic-us + us) sm-resources_
    sm-resources_ = timer
    timers_.add timer

  /**
  Waits until the $condition is true. The machine handles other events in
    the meantime.

  Throws "STATE_CHANGED" if the state was left in the meantime.
  */
  await [condition] -> none:
    machine.sm-await_ this condition

  sm-enter_ machine/Machine -> none:
    sm-machine_ = machine
    enter

  sm-leave_ -> none:
    try:
      resource := sm-resources_
      sm-resources_ = null
      while resource:
        resource.stop
        resource = resource.sm-next_
      critical-do --no-respect-deadline: leave
    finally:
      sm-machine_ = null

monitor Gate_:
  do [block]: return block.call

abstract class Resource_:
  sm-next_/Resource_?
  constructor .sm-next_:
  abstract stop -> none

class Run_ extends Resource_:
  task_/Task? := null
  constructor next/Resource_?: super next
  stop -> none: task_.cancel

class Timer_ extends Resource_:
  sm-state_/State? := ?
  code_/Lambda
  deadline_/int
  index_/int := -1

  constructor .sm-state_ .code_ .deadline_ next/Resource_?: super next

  stop -> none:
    sm-state_ = null
    timers_.remove this

  fire -> none:
    state := sm-state_
    if not state: return
    machine := state.sm-machine_
    if not machine: return
    // The code might wait, and the state might be left in the meantime.
    catch --unwind=(: not (it == "STATE_CHANGED" and not state.is-active)):
      machine.event:
        if identical sm-state_ state and state.is-active: code_.call

timers_/Timers_ ::= Timers_

/**
The timers of all machines.

A heap, with one task that only exists while there are timers.
*/
monitor Timers_:
  heap_/List := []
  task_/Task? := null

  add timer/Timer_ -> none:
    timer.index_ = heap_.size
    heap_.add timer
    move-up_ timer.index_
    if not task_: task_ = task --name="State timers":: run_

  remove timer/Timer_ -> none:
    remove_ timer

  remove_ timer/Timer_ -> none:
    index := timer.index_
    if index < 0: return
    timer.index_ = -1
    last/Timer_ := heap_.remove-last
    if index == heap_.size: return
    heap_[index] = last
    last.index_ = index
    move-up_ index
    move-down_ last.index_

  /** Waits for the next timer that is due. Returns null if there are no timers. */
  take -> Timer_?:
    while true:
      if heap_.is-empty:
        task_ = null
        return null
      first/Timer_ := heap_[0]
      if first.deadline_ <= Time.monotonic-us:
        remove_ first
        return first
      try-await --deadline=first.deadline_: heap_.is-empty or not identical heap_[0] first

  move-up_ index/int -> none:
    timer/Timer_ := heap_[index]
    while index > 0:
      parent-index := (index - 1) / 2
      parent/Timer_ := heap_[parent-index]
      if parent.deadline_ <= timer.deadline_: break
      heap_[index] = parent
      parent.index_ = index
      index = parent-index
    heap_[index] = timer
    timer.index_ = index

  move-down_ index/int -> none:
    size := heap_.size
    timer/Timer_ := heap_[index]
    while true:
      child-index := index * 2 + 1
      if child-index >= size: break
      child/Timer_ := heap_[child-index]
      if child-index + 1 < size:
        right/Timer_ := heap_[child-index + 1]
        if right.deadline_ < child.deadline_:
          child-index++
          child = right
      if timer.deadline_ <= child.deadline_: break
      heap_[index] = child
      child.index_ = index
      index = child-index
    heap_[index] = timer
    timer.index_ = index

run_ -> none:
  while timer := timers_.take:
    // In its own task, so that slow code doesn't delay the other timers.
    task --name="State timer":: timer.fire
