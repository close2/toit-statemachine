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
  // Only created when a task has to wait for the machine.
  sm-gate_/Gate_? := null
  sm-owner_/Task? := null
  sm-state_/State? := null
  sm-next_/State? := null
  sm-is-changing_/bool := false
  sm-lent-to_/Task? := null

  /**
  The current state, or null if the machine isn't started or is stopped.

  If the state has outer states, this is the innermost one.
  */
  current -> State?:
    // Without this check, a method that forgets `event` would work until
    //   two tasks use the machine.
    if not identical sm-owner_ Task.current: throw "NOT_IN_EVENT"
    return sm-state_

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
      sm-change_: critical-do --no-respect-deadline: sm-leave-until_ null

  /**
  Calls the $block as an event.

  Other tasks that call this method wait until the event is done. A call from
    inside of an event belongs to that event.
  If the event called $State.become, then the state changes when the block
    is done. If the block throws, the state doesn't change.
  */
  event [block] -> any:
    self := Task.current
    owner := sm-owner_
    if identical owner self: return block.call
    if owner:
      // The state of the task's `run` is being left, and the change waits for the task.
      if identical sm-lent-to_ self: throw "STATE_CHANGED"
      sm-gate-or-create_.acquire this self
    else:
      // The common case needs no monitor: tasks only switch when they wait.
      sm-owner_ = self
    result := null
    try:
      result = block.call
    finally: | is-exception _ |
      if sm-next_:
        try:
          if is-exception: sm-drop-next_
          else: sm-enter-next_
        finally:
          sm-release_
      else:
        sm-release_
    return result

  sm-release_ -> none:
    sm-owner_ = null
    gate := sm-gate_
    if gate: critical-do --no-respect-deadline: gate.notify

  sm-gate-or-create_ -> Gate_:
    gate := sm-gate_
    if not gate:
      gate = Gate_
      sm-gate_ = gate
    return gate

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
      gate := sm-gate-or-create_
      sm-owner_ = null
      try:
        // The condition may call methods of the machine, and thus runs as its owner.
        gate.wait this self: (not state or state.is-active) ? condition.call : true
      finally:
        // The rest of the event must own the machine, also after a timeout or
        //   a cancelation.
        if not identical sm-owner_ self:
          critical-do --no-respect-deadline: gate.acquire this self
      if state and not state.is-active: throw "STATE_CHANGED"

  sm-become_ next/State -> none:
    if sm-next_ or sm-is-changing_: throw "ALREADY_CHANGING_STATE"
    if next.sm-machine_ or (identical next.sm-resources_ DONE_): throw "STATE_REUSED"
    sm-next_ = next

  /** Forgets the next state. What it owns is closed, as it is never entered. */
  sm-drop-next_ -> none:
    next := sm-next_
    sm-next_ = null
    if next: next.sm-discard_

  sm-change_ [block] -> none:
    sm-is-changing_ = true
    try:
      block.call
    finally:
      sm-is-changing_ = false
      // Only set if an `enter` or `leave` failed.
      sm-drop-next_

  /** Changes to the next state, and to the ones that `enter` asks for. */
  sm-enter-next_ -> none:
    sm-is-changing_ = true
    try:
      while true:
        maybe-next := sm-next_
        if not maybe-next: break
        next/State := maybe-next
        // Find the outer state that stays active.
        common := next.outer
        while common and not common.sm-machine_: common = common.outer
        // If a `leave` throws, the change is still completed.
        try:
          // The cleanup must not be interrupted by timeouts or a cancelation.
          if not identical sm-state_ common:
            critical-do --no-respect-deadline: sm-leave-until_ common
        finally:
          sm-next_ = null
          // A `become` in `enter` is allowed.
          sm-is-changing_ = false
          try:
            sm-enter-from_ next common
          finally:
            sm-is-changing_ = true
            // An `enter` of an outer state failed, or changed the state.
            if not next.sm-machine_: next.sm-discard_
    finally:
      sm-is-changing_ = false
      // Only set if an `enter` or `leave` failed.
      if sm-next_: sm-drop-next_

  /** Leaves states until the state $common is the current one. Must be in a critical section. */
  sm-leave-until_ common/State? -> none:
    current := sm-state_
    if identical current common: return
    state/State := current
    resources := state.sm-resources_
    try:
      for resource := resources; resource; resource = resource.sm-next_:
        resource.stop this
      state.leave
    finally:
      state.sm-resources_ = DONE_
      state.sm-machine_ = null
      sm-state_ = state.outer
      if resources:
        try:
          State.sm-close-all_ resources
        finally:
          sm-leave-until_ common
      else:
        sm-leave-until_ common

  /** Enters the outer states of the $state that aren't active, then the state. */
  sm-enter-from_ state/State common/State? -> none:
    outer := state.outer
    if not identical outer common: sm-enter-from_ outer common
    // An `enter` of an outer state changed the state.
    if sm-next_: return
    sm-state_ = state
    state.sm-machine_ = this
    state.enter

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

  /** Whether the state was left, or was dropped without being entered. */
  sm-is-done_ -> bool: return identical sm-resources_ DONE_

  /** Called when the state is entered. Outer states are entered first. */
  enter -> none:

  /**
  Called when the state is left, however that happens. Inner states are
    left first.

  Isn't interrupted by timeouts or cancelation. The timers of the state are
    stopped, and the tasks of $run are done with their cleanup. What the state
    owns (see $own) is closed afterwards.
  */
  leave -> none:

  /**
  Changes the state to $next, when the current event is done.

  Throws "STATE_CHANGED" if this state was left in the meantime.

  From this call on, the $next state is either entered, and left later, or
    what it owns (see $own) is closed. That is also the case if this method
    throws, or if the rest of the event throws.
  */
  become next/State -> none:
    machine := sm-machine_
    // The common case: called in an event, in the state that is active.
    if machine:
      active/Machine := machine
      if identical active.sm-owner_ Task.current and not active.sm-next_
          and not active.sm-is-changing_ and not next.sm-machine_
          and not identical next.sm-resources_ DONE_:
        active.sm-next_ = next
        return
    is-accepted := false
    try:
      event:
        sm-machine_.sm-become_ next
        is-accepted = true
    finally:
      if not is-accepted: next.sm-discard_

  /**
  Calls the $block as an event of the machine, if the machine is still in
    this state. Otherwise throws "STATE_CHANGED".

  For code in $run, which isn't an event by itself.
  */
  event [block] -> any:
    return machine.event:
      if not sm-machine_: throw "STATE_CHANGED"
      block.call

  /**
  Makes this state the owner of the $resource, which must have a `close` method.

  The $resource is closed after $leave, or when it is clear that the state
    is never entered. Resources are closed in reverse order.
  Can be called in the constructor. Returns the $resource.
  */
  own resource/any -> any:
    if sm-is-done_:
      // Typically code in `run` that was too slow.
      try:
        critical-do --no-respect-deadline: resource.close
      finally:
        throw "STATE_CHANGED"
    sm-resources_ = Owned_ resource sm-resources_
    return resource

  /**
  Runs the $code in a task that is canceled when this state is left.

  Typically called in $enter. An uncaught exception in the $code ends the
    program, as in every task. The exception "STATE_CHANGED" of code that
    comes too late (see $become and $event) is not an error: it just ends
    the task.
  */
  run code/Lambda -> none:
    machine  // Must be active.
    run := Run_ sm-resources_
    sm-resources_ = run
    run.task_ = task::
      try:
        // The state might be left before the task starts.
        if not run.is-stopped_:
          catch --unwind=(: not (it == "STATE_CHANGED" and run.is-stopped_)):
            code.call
      finally:
        sm-unlink_ run
        critical-do --no-respect-deadline: run.done_.set null

  /**
  Calls the $code as an event after the given time, unless this state was left
    before.

  Typically called in $enter. Doesn't need a task while it waits.
  The result can be used to cancel the timer earlier.
  */
  after --h/int=0 --m/int=0 --s/int=0 --ms/int=0 --us/int=0 code/Lambda -> Timeout:
    machine  // Must be active.
    us += ((h * 60 + m) * 60 + s) * 1_000_000 + ms * 1_000
    timer := Timer_ this code (Time.monotonic-us + us) sm-resources_
    sm-resources_ = timer
    timers_.add timer
    return timer

  /**
  Waits until the $condition is true. The machine handles other events in
    the meantime.

  Throws "STATE_CHANGED" if the state was left in the meantime.
  */
  await [condition] -> none:
    machine.sm-await_ this condition

  /** Closes what the state owns, if it is clear that the state is never entered. */
  /** Forgets a timer or a task that is done, so that a state that lives long doesn't collect them. */
  sm-unlink_ resource/Resource_ -> none:
    current := sm-resources_
    if identical current DONE_: return
    if identical current resource:
      sm-resources_ = resource.sm-next_
      return
    while current:
      next := current.sm-next_
      if identical next resource:
        current.sm-next_ = resource.sm-next_
        return
      current = next

  sm-discard_ -> none:
    if is-active or sm-is-done_: return
    resources := sm-resources_
    sm-resources_ = DONE_
    try:
      if resources: critical-do --no-respect-deadline: sm-close-all_ resources
    finally:
      // An outer state that isn't active was created for this state.
      if outer: outer.sm-discard_

  /** Must be in a critical section. */
  static sm-close-all_ resource/Resource_? -> none:
    if not resource: return
    try:
      resource.close
    finally:
      sm-close-all_ resource.sm-next_

/** Where tasks wait for a machine that is busy. */
monitor Gate_:
  acquire machine/Machine task/Task -> none:
    await: machine.sm-owner_ == null
    machine.sm-owner_ = task

  /** Lets the tasks that wait look at the machine again. */
  notify -> none:

  wait machine/Machine task/Task [condition] -> none:
    await:
      if machine.sm-owner_:
        false
      else:
        machine.sm-owner_ = task
        result := condition.call
        if not result: machine.sm-owner_ = null
        result

DONE_/Resource_ ::= Resource_ null

/** Something that ends with its state. */
class Resource_:
  sm-next_/Resource_? := ?
  constructor .sm-next_:
  /** Called before `leave`. */
  stop machine/Machine -> none:
  /** Called after `leave`, or if the state is never entered. */
  close -> none:

class Owned_ extends Resource_:
  resource_/any
  constructor .resource_ next/Resource_?: super next
  close -> none: resource_.close

class Run_ extends Resource_:
  task_/Task? := null
  done_/monitor.Latch ::= monitor.Latch
  is-stopped_/bool := false
  constructor next/Resource_?: super next

  stop machine/Machine -> none:
    is-stopped_ = true
    task_.cancel
    // The code itself changed the state: it can't wait for its own end.
    if identical task_ Task.current: return
    // Wait for the cleanup of the code. If it calls the machine, it must not wait
    //   for this event.
    machine.sm-lent-to_ = task_
    try:
      done_.get
    finally:
      machine.sm-lent-to_ = null

/** A timer of a state, as returned by $State.after. */
interface Timeout:
  /** Stops the timer. Does nothing if it is already done. */
  cancel -> none

class Timer_ extends Resource_ implements Timeout:
  sm-state_/State? := ?
  code_/Lambda
  deadline_/int
  index_/int := -1

  constructor .sm-state_ .code_ .deadline_ next/Resource_?: super next

  stop machine/Machine -> none:
    sm-state_ = null
    timers_.remove this

  cancel -> none:
    state := sm-state_
    if not state: return
    sm-state_ = null
    timers_.remove this
    state.sm-unlink_ this

  fire -> none:
    state := sm-state_
    if not state: return
    machine := state.sm-machine_
    if not machine: return
    // The code might wait, and the state might be left in the meantime.
    catch --unwind=(: not (it == "STATE_CHANGED" and not state.is-active)):
      machine.event:
        if identical sm-state_ state and state.is-active:
          // The timer is done, and a state that lives long must not collect them.
          sm-state_ = null
          state.sm-unlink_ this
          code_.call

timers_/Timers_ ::= Timers_

/**
The timers of all machines.

A heap, with one task that only exists while there are timers. The heap needs
  no lock, as tasks only switch when they wait. The task is only woken if the
  first timer changed.
*/
class Timers_:
  heap_/List := []
  task_/Task? := null
  signal_/Signal_ ::= Signal_
  is-changed_/bool := false

  add timer/Timer_ -> none:
    timer.index_ = heap_.size
    heap_.add timer
    move-up_ timer.index_
    if timer.index_ == 0: wake_
    if not task_: task_ = task --name="State timers":: timers_.run_

  remove timer/Timer_ -> none:
    index := timer.index_
    if index < 0: return
    timer.index_ = -1
    last/Timer_ := heap_.remove-last
    if index != heap_.size:
      heap_[index] = last
      last.index_ = index
      move-up_ index
      move-down_ last.index_
    if index == 0: wake_

  wake_ -> none:
    if is-changed_: return
    is-changed_ = true
    critical-do --no-respect-deadline: signal_.notify

  run_ -> none:
    while true:
      is-changed_ = false
      if heap_.is-empty:
        task_ = null
        return
      first/Timer_ := heap_[0]
      if first.deadline_ <= Time.monotonic-us:
        remove first
        // In its own task, so that slow code doesn't delay the other timers.
        task --name="State timer":: first.fire
      else:
        signal_.wait --deadline=first.deadline_: is-changed_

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

monitor Signal_:
  notify -> none:
  wait --deadline/int [condition] -> none:
    try-await --deadline=deadline condition
