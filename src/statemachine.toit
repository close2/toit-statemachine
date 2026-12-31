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
  // Whether the end of an event changes states. The code that runs then can't wait for others.
  sm-is-finishing_/bool := false
  sm-lent-to_/Task? := null
  // The state that is entered next, once all its outer states are entered.
  sm-entering_/State? := null
  // The regions whose states change at the end of the event.
  sm-pending_/Region_? := null
  // The state whose `enter` failed, and its exception, until that is handled.
  sm-failed-state_/State? := null
  sm-exception_/any := null
  // What the state owned before its `enter`, and how often that was called.
  sm-mark_/Resource_? := null
  sm-attempts_/int := 0

  /**
  The current state, or null if the machine isn't started or is stopped.

  If the state has outer states, this is the innermost one.
  */
  current -> State?:
    // Without this check, a method that forgets `event` would work until
    //   two tasks use the machine.
    if not identical sm-owner_ Task.current: throw "NOT_IN_EVENT"
    return sm-state_

  /**
  Enters the $initial state.

  If this method throws, then the state is either active, because its $State.enter failed, or
    what it owns (see $State.own) is closed.
  */
  start initial/State -> none:
    sm-or-discard_ initial: event:
      if sm-state_: throw "ALREADY_STARTED"
      sm-become_ initial

  /**
  Leaves all states.

  The machine can be started again.
  Throws "ALREADY_CHANGING_STATE" if it's called in an event that has already called $State.become,
    or in $State.leave.
  Waits for the current event, even if the task is canceled or has a timeout. So this method can
    be used for the cleanup of a task.
  */
  stop -> none:
    critical-do --no-respect-deadline:
      try:
        // If an earlier change was given up, because there wasn't enough memory, then this event
        // completes it.
        if sm-has-changes_ or sm-pending_: event: null
      finally:
        event:
          // The `enter` of a region may stop the machine.
          if sm-next_ or sm-is-changing_ or (sm-pending_ and not sm-is-finishing_): throw "ALREADY_CHANGING_STATE"
          sm-retry_: sm-leave-all_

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
    if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 (sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0)  // Never true.
    try:
      result = block.call
    finally: | is-exception _ |
      if not identical sm-owner_ self:
        // The state was left while the block waited. The machine belongs to another task now.
      else if sm-next_ or sm-pending_ or sm-entering_ or sm-failed-state_:
        sm-is-finishing_ = true
        failure/any := null
        end/int? := null
        // Without memory, even calling $sm-retry_ can fail. Nobody else would finish the change.
        while true:
          try:
            // Timeouts and cancelations must not leave the machine in the middle of a change.
            // Both continue where they stopped.
            critical-do --no-respect-deadline:
              if is-exception: sm-drop-changes_
              else: failure = sm-finish-changes_
          finally: | is-finish-exception exception |
            if is-finish-exception:
              if sm-is-memory-error_ exception.value:
                now := Time.monotonic-us
                if not end: end = now + SM-MAX-WAIT-US_
                if now < end:
                  sm-let-others-run_
                  continue
              failure = exception
            // Otherwise the exception would continue, and the machine would never be released.
            break
        sm-is-finishing_ = false
        sm-owner_ = null
        if sm-gate_: sm-notify_
        if failure: rethrow failure.value failure.trace
      else:
        sm-owner_ = null
        if sm-gate_: sm-notify_
    return result

  /**
  Wakes the tasks that wait for the machine.

  Must not fail before it has started. So it needs no more stack than what $event has reserved.
  */
  sm-notify_ -> none:
    gate := sm-gate_ as Gate_
    end/int? := null
    while true:
      try:
        critical-do --no-respect-deadline: gate.notify
        // Otherwise a task that calls one event after the other could keep the machine forever.
        if gate.waiting_ > 0: sm-let-others-run_
        return
      finally: | is-exception exception |
        if is-exception and sm-is-memory-error_ exception.value:
          now := Time.monotonic-us
          if not end: end = now + SM-MAX-WAIT-US_
          if now < end:
            sm-let-others-run_
            continue

  /** The machine that a region belongs to, or this machine if it isn't a region. */
  sm-root_ -> Machine: return this

  /** The state that contains this region, or null if this machine isn't a region. */
  sm-host_ -> State?: return null

  /** Whether $sm-finish-changes_ has to do something, apart from the regions. */
  sm-has-changes_ -> bool:
    return sm-next_ != null or sm-entering_ != null or sm-failed-state_ != null

  /**
  Does what $State.become asked for, also in the regions.

  Must be in a critical section.

  Returns the exception that must be thrown when the event is done, or null. Such an exception
    doesn't stop the change.
  Without memory, not even a call is sure to work, as it might need a larger stack. So each step
    of the loop can be repeated, and everything that a step needs is still in the fields.
    A single `try` is enough for that. They are expensive compared to the rest.
  */
  sm-finish-changes_ -> any:
    if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0  // Never true.
    failure/any := null
    handling/State? := null
    // Whether to ignore the `become` of a `failed` that has thrown.
    is-dropping := false
    end/int? := null
    while true:
      try:
        while true:
          if is-dropping:
            if sm-next_: sm-drop-next_
            is-dropping = false
          else if sm-failed-state_:
            failed := sm-failed-state_ as State
            exception := sm-exception_
            // If `enter` fails, then its `become` doesn't count.
            if sm-next_: sm-drop-next_
            if failed.sm-machine_ and sm-is-memory-error_ exception.value and sm-attempts_++ < SM-MAX-ENTER-ATTEMPTS_:
              // First, so that no task of the failed attempt starts.
              sm-retry_: sm-undo-enter_ failed
              sm-retry_: critical-do --no-respect-deadline: sleep --ms=10
              sm-call-enter_ failed
              continue
            if sm-entering_: sm-drop-entering_
            handling = failed
            sm-failed-state_ = null
            is-handled := sm-handle-failure_ failed exception.value
            handling = null
            sm-exception_ = null
            sm-mark_ = null
            if not is-handled: failure = exception
          else if sm-next_:
            next := sm-next_ as State
            // The `enter` of an outer state changed the state.
            if sm-entering_: sm-drop-entering_
            sm-is-changing_ = true
            // Find the state that stays active.
            common/State? := next
            while common and not common.sm-machine_: common = common.outer
            sm-leave-until_ common
            if not identical next common: sm-entering_ = next
            sm-next_ = null
            // A `become` in `enter` is allowed.
            sm-is-changing_ = false
            sm-attempts_ = 0
          else if sm-entering_:
            next := sm-entering_ as State
            // Outer states are entered first.
            state/State := next
            outer := state.outer
            while outer and not outer.sm-machine_:
              state = outer
              outer = state.outer
            if state.sm-machine_ or state.sm-is-done_ or not identical sm-state_ outer:
              // The `enter` of an outer state stopped the machine.
              sm-drop-entering_
            else:
              sm-attempts_ = 0
              sm-call-enter_ state
              if state.sm-machine_ and identical state next: sm-entering_ = null
          else if sm-pending_:
            region := sm-pending_ as Region_
            // The region has no next state, if the machine has left the state of the region.
            if region.sm-has-changes_:
              region-failure := region.sm-finish-changes_
              if region-failure: failure = region-failure
            else:
              sm-pending_ = region.sm-pending-link_
              region.sm-is-pending_ = false
          else:
            return failure
      finally: | is-exception exception |
        if is-exception:
          sm-is-changing_ = false
          is-repeated := false
          if sm-is-memory-error_ exception.value:
            now := Time.monotonic-us
            if not end: end = now + SM-MAX-WAIT-US_
            is-repeated = now < end
            if is-repeated:
              if handling: sm-failed-state_ = handling
              sm-let-others-run_
          if handling and not is-repeated:
            // The exception of `failed` replaces the one that it should have handled.
            failure = exception
            is-dropping = true
            is-repeated = true
          else if not sm-is-memory-error_ exception.value:
            // The step is done, although it has thrown.
            failure = exception
            is-repeated = true
          handling = null
          if is-repeated: continue

  /** The event failed: all states stay as they are. */
  sm-drop-changes_ -> none:
    failure/any := null
    while sm-next_ or sm-pending_:
      try:
        if sm-next_:
          sm-drop-next_
        else:
          // Closing a resource can run any code.
          region := sm-pending_ as Region_
          if region.sm-next_:
            region.sm-drop-next_
          else:
            sm-pending_ = region.sm-pending-link_
            region.sm-is-pending_ = false
      finally: | is-exception exception |
        if is-exception and not sm-is-memory-error_ exception.value:
          failure = exception
          continue
    if failure: rethrow failure.value failure.trace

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
  Throws "ALREADY_CHANGING_STATE" if the event has already called $State.become, and in
    $State.enter, $State.leave and $State.failed. The state would only change after the event.
  */
  await [condition] -> none:
    sm-await_ null null condition

  /**
  Variant of $(await [condition]).

  Stops waiting at the $deadline, as returned by $Time.monotonic-us. In that case returns
    false, instead of throwing. Checks the $condition at least once.
  */
  await --deadline/int? [condition] -> bool:
    return sm-await_ null deadline condition

  sm-await_ state/State? deadline/int? [condition] -> bool:
    return event:
      if sm-next_ or sm-pending_ or sm-is-changing_ or sm-is-finishing_: throw "ALREADY_CHANGING_STATE"
      self := Task.current
      gate := sm-gate-or-create_
      sm-owner_ = null
      result := false
      try:
        // The condition may call methods of the machine, and thus runs as its owner.
        result = gate.wait this self deadline: (not state or state.is-active) ? condition.call : true
      finally:
        // The rest of the event must own the machine, also after a timeout or
        //   a cancelation.
        if not identical sm-owner_ self:
          sm-retry_: critical-do --no-respect-deadline: gate.acquire this self
      if state and not state.is-active: throw "STATE_CHANGED"
      result

  sm-become_ next/State -> none:
    sm-check-next_ next
    next.sm-claim_
    sm-next_ = next

  sm-check-next_ next/State -> none:
    if next.sm-claimed-for_ and not next.sm-machine_: throw "STATE_REUSED"
    if sm-next_ or sm-is-changing_: throw "ALREADY_CHANGING_STATE"
    if next.sm-machine_:
      // The machine can go back to an outer state, which leaves the inner states.
      if not identical next.sm-machine_ this or identical next sm-state_: throw "STATE_REUSED"
    else:
      if next.sm-is-done_: throw "STATE_REUSED"
      for outer := next.outer; outer; outer = outer.outer:
        if outer.sm-machine_:
          if not identical outer.sm-machine_ this: throw "OUTER_STATE_OF_OTHER_MACHINE"
          break
        if outer.sm-claimed-for_ or outer.sm-is-done_: throw "STATE_REUSED"

  /** Forgets the next state. What it owns is closed, as it is never entered. Can be repeated. */
  sm-drop-next_ -> none:
    try:
      if sm-next_: sm-next_.sm-discard_
    finally: | is-exception exception |
      if not is-exception or not sm-is-memory-error_ exception.value: sm-next_ = null

  /** Variant of $sm-drop-next_ for a state whose outer states might be entered. */
  sm-drop-entering_ -> none:
    try:
      if sm-entering_: sm-entering_.sm-discard_
    finally: | is-exception exception |
      if not is-exception or not sm-is-memory-error_ exception.value: sm-entering_ = null

  /**
  Leaves all states. Must be in a critical section.

  Must be called again if it runs out of memory.
  */
  sm-leave-all_ -> none:
    failure/any := null
    while sm-state_:
      try:
        sm-is-changing_ = true
        sm-leave-until_ null
      finally: | is-exception exception |
        sm-is-changing_ = false
        if is-exception and not sm-is-memory-error_ exception.value:
          failure = exception
          continue
    if failure: rethrow failure.value failure.trace

  /**
  Leaves states until the state $common is the current one.

  Must be in a critical section. If this method throws, it must be called again.
  */
  sm-leave-until_ common/State? -> none:
    while not identical sm-state_ common:
      state/State := sm-state_
      resources := state.sm-resources_
      if not resources:
        // From now on, nothing can be added.
        state.sm-resources_ = DONE_
        state.leave
      else if not identical resources DONE_:
        state.sm-end_ sm-root_ --is-entered
      // Otherwise the state is already left, but its `leave` failed.
      state.sm-machine_ = null
      sm-state_ = state.outer

  sm-call-enter_ state/State -> none:
    sm-failed-state_ = null
    sm-state_ = state
    state.sm-machine_ = this
    // An outer state must not keep the first of its inner states alive.
    state.sm-claimed-for_ = state
    sm-mark_ = state.sm-resources_
    try:
      state.enter
      // Must not keep the resource alive.
      sm-mark_ = null
    finally: | is-exception exception |
      if is-exception:
        // Any call can fail if there isn't enough memory. So don't call anything here.
        sm-exception_ = exception
        sm-failed-state_ = state
        return

  /** Ends everything that the `enter` of the $state has started. Can be repeated. */
  sm-undo-enter_ state/State -> none:
    while state.sm-resources_ and not identical state.sm-resources_ sm-mark_:
      resource/Resource_ := state.sm-resources_
      try:
        resource.stop sm-root_
        resource.close
      finally: | is-exception exception |
        if not is-exception or not sm-is-memory-error_ exception.value:
          // Stopping can unlink the resource.
          if identical state.sm-resources_ resource: state.sm-resources_ = resource.sm-next_

  /**
  Asks the $state what to do about the $failure of its code. Must be called in an event.

  Returns false if nobody handles it.
  */
  sm-handle-failure_ state/State failure/any -> bool:
    is-handled := false
    // Other tasks must be able to release memory, even if `failed` leads to the same failure again.
    if sm-is-memory-error_ failure: sm-let-others-run_
    root := sm-root_
    was-finishing := root.sm-is-finishing_
    // For a region, `failed` can also change the state that contains it.
    earlier-next := root.sm-next_
    try:
      sm-retry_:
        if root.sm-next_ and not identical root.sm-next_ earlier-next: root.sm-drop-next_
        if sm-is-memory-error_ failure: critical-do --no-respect-deadline: sleep --ms=10
        // If the code fails, then its `become` doesn't count.
        if sm-next_: sm-drop-next_
        // Can't wait, no matter where the failure comes from.
        root.sm-is-finishing_ = true
        is-handled = state.failed failure
    finally: | is-exception _ |
      root.sm-is-finishing_ = was-finishing
      if is-exception and root.sm-next_ and not identical root.sm-next_ earlier-next:
        sm-retry_: root.sm-drop-next_
    return is-handled

/**
A state of a $Machine.

An object is used for one stay in the state: every $become needs a new one.
*/
abstract class State:
  sm-machine_/Machine? := null
  sm-resources_/Resource_? := null
  /**
  The state, for which a machine has accepted this one: either itself, or one of its inner states.

  Is null if no machine has accepted this state yet.
  */
  sm-claimed-for_/State? := null
  /** Whether $sm-end_ has started. */
  sm-is-ending_/bool := false

  /**
  The state that contains this state, if any.

  A change between states that have the same outer state object neither leaves
    the outer state nor touches its fields.

  Inner states override this method, typically with a field:

  ```
  class Idle extends State:
    outer/Online
    constructor .outer:
  ```

  The outer state must not change while the machine is in this state.
  */
  outer -> State?: return null

  /**
  The machine of this state.

  Throws if the state isn't active.
  */
  machine -> Machine:
    if not sm-machine_: throw "STATE_CHANGED"
    return sm-machine_.sm-root_

  /** Whether the machine is in this state. */
  is-active -> bool: return sm-machine_ != null

  /** Whether the state was left, or was dropped without being entered. */
  sm-is-done_ -> bool: return identical sm-resources_ DONE_

  /**
  Called when the state is entered. Outer states are entered first.

  Isn't interrupted by timeouts or cancelation, as the machine is in this
    state afterwards. All other events wait: use $run for work that takes time, or to $await something.
  If this method throws, the machine still is in this state, and $failed is called.

  If there isn't enough memory, then everything that this method has added with $run, $after,
    $own and $region is ended, and this method is called again. So own a resource that
    was given to the constructor there, and not in this method.
  */
  enter -> none:

  /**
  Called when the state is left, however that happens. Inner states are
    left first.

  Isn't interrupted by timeouts or cancelation. The timers of the state are
    stopped, and the tasks of $run are done with their cleanup. What the state
    owns (see $own) is closed afterwards.
  Isn't called again if it throws, not even if it runs out of memory.
  */
  leave -> none:

  /**
  Called as an event if $enter, or the code of $run or $after, throws the $exception.

  Typically changes to a state for failures, and returns true. If it returns false, then
    the exception isn't handled: that ends the program, or for $enter, it is thrown in
    the event that changed the state.
  By default asks the outer state. If there is none, and this is a state of a $region, then asks the
    state that contains the region.
  If this method throws, then the state doesn't change, and its exception replaces the $exception.

  Is called again if it runs out of memory.
  */
  failed exception/any -> bool:
    outer-state := outer
    if not outer-state and sm-machine_: outer-state = sm-machine_.sm-host_
    return outer-state != null and outer-state.failed exception

  /**
  Changes the state to $next, when the current event is done.

  Throws "STATE_CHANGED" if this state was left in the meantime.

  From this call on, the $next state is either entered, and left later, or
    what it owns (see $own) is closed. That is also the case if this method
    throws, or if the rest of the event throws.

  If $next is an outer state of this state, then only the inner states are
    left. The outer state stays active, and isn't entered again.
  */
  become next/State -> none:
    machine := sm-machine_
    // The common case: called in an event, in the state that is active.
    if machine:
      active/Machine := machine
      if identical active.sm-owner_ Task.current and not active.sm-next_
          and not active.sm-is-changing_ and not next.sm-machine_
          and not next.sm-claimed-for_
          and not identical next.sm-resources_ DONE_ and not active.sm-entering_:
        // Only the outer state of this state is known to be active.
        next-outer := next.outer
        if not next-outer or identical next-outer outer:
          next.sm-claimed-for_ = next
          active.sm-next_ = next
          return
    sm-or-discard_ next: event: sm-machine_.sm-become_ next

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
    is never entered. Resources are closed in reverse order. If `close` runs out of memory,
    then it is called again.
  Can be called in the constructor. Returns the $resource.
  */
  own resource/any -> any:
    if sm-is-done_:
      // Typically code in `run` that was too slow.
      try:
        sm-retry_: critical-do --no-respect-deadline: resource.close
      finally:
        throw "STATE_CHANGED"
    sm-resources_ = Owned_ resource sm-resources_
    return resource

  /**
  Gives up the ownership of the $resource, so that it isn't closed with this state.

  Used to pass it on: `become (Paused (release link))`. The constructor of the
    next state should $own it.
  Returns the $resource.
  */
  release resource/any -> any:
    for current := sm-resources_; current; current = current.sm-next_:
      if current is Owned_ and identical (current as Owned_).resource_ resource:
        sm-unlink_ current
        return resource
    throw "NOT_OWNER"

  /**
  Runs the $code in a task that is canceled when this state is left.

  Typically called in $enter. If the $code throws, then $failed decides what happens. By
    default that ends the program, as in every task.
  Once the state is being left, exceptions of the $code just end the task. That includes
    "STATE_CHANGED" of code that comes too late; see $become and $event. If the $code itself
    changes the state, and the $enter of the next state throws, then only $failed of the next state
    is told.
  If $background is true, then the task doesn't keep the program alive. By default, it is
    a background task if the current task is one. In $enter, that is the task that changed
    the state. So it's better to give this argument if it matters.
  */
  run code/Lambda --background/bool?=null -> none:
    sm-add_:
      run := Run_ sm-resources_
      sm-retry_: run.task_ = task --background=background:: run.run_ this code
      run

  /**
  Calls the $code as an event after the given time, unless this state was left
    before.

  Typically called in $enter. Doesn't need a task while it waits.
  If the $code throws, then $failed decides what happens. If it runs out of memory, then
    it is called again.
  If $background is true, then the timer doesn't keep the program alive. See $run for the default.
  The result can be used to stop or to restart the timer.

  Looks for a timer that ends among the newer timers, tasks and resources of the state. So a state
    shouldn't have thousands of them at the same time.
  */
  after --h/int=0 --m/int=0 --s/int=0 --ms/int=0 --us/int=0 --background/bool?=null code/Lambda -> Timeout:
    if background == null: background = Task_.current.background
    timer := Timer_ this code (background ? background-timers_ : timers_)
    timer.restart --h=h --m=m --s=s --ms=ms --us=us
    return timer

  /**
  Starts a second state machine inside of this state.

  The states of the region and the inner states of this state are independent
    of each other. For example, a connection can be idle or busy, and at the
    same time have data that must be acknowledged or not.

  The region shares the events with the machine: only one event at a time. Its
    states are normal states. Their $machine is the machine of this state, and
    their $become changes the state of the region.
  All states of the region are left before this state is left.

  Typically called in $enter. Enters the $initial state immediately. If that
    fails, then this method throws, and doesn't call $failed of this state. What
    the $initial state owns (see $own) is then closed, now or when it is left.
  */
  region initial/State -> Region:
    return sm-or-discard_ initial: event:
      region/Region_? := null
      sm-add_:
        region = Region_ machine sm-resources_
        region.resource_
      region.sm-become-now_ initial
      region.sm-host_ = this
      region

  /**
  Adds the resource that the $block returns, and returns it.

  Throws "STATE_CHANGED" if this state was or is being left.
  */
  sm-add_ [block] -> Resource_:
    return event:
      // The states of a region are left first. Their `leave` can't add anything here.
      if sm-is-done_ or sm-is-ending_: throw "STATE_CHANGED"
      sm-resources_ = block.call
      sm-resources_

  /**
  Waits until the $condition is true. The machine handles other events in
    the meantime.

  Throws "STATE_CHANGED" if the state was left in the meantime.
  */
  await [condition] -> none:
    machine.sm-await_ this null condition

  /** See $(Machine.await --deadline [condition]). Also throws "STATE_CHANGED". */
  await --deadline/int? [condition] -> bool:
    return machine.sm-await_ this deadline condition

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

  /** Closes what the state owns, if it is clear that the state is never entered. Can be repeated. */
  sm-discard_ --next/State=this -> none:
    // Another state that will be entered might need the same outer states.
    if is-active or (sm-claimed-for_ and not identical sm-claimed-for_ next): return
    try:
      if not sm-is-done_: critical-do --no-respect-deadline: sm-end_ null --no-is-entered
    finally:
      // An outer state that isn't active was created for this state.
      outer-state := outer
      if outer-state: outer-state.sm-discard_ --next=next

  /** Marks this state, and all outer states that aren't active yet. Then no other machine can use them. */
  sm-claim_ -> none:
    for state/State? := this; state and not state.sm-machine_; state = state.outer:
      state.sm-claimed-for_ = this

  /**
  Ends everything that belongs to this state.

  If $is-entered is true, then first stops the resources, and calls $leave.

  Must be in a critical section. Once this method has started, it continues with the next resource
    if something throws, and throws the exception at the end. The rest of the resources is only
    known here. So it can't leave that to a call, for which there might not be enough memory.
  */
  sm-end_ root/Machine? --is-entered/bool -> none:
    if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0  // Never true.
    sm-is-ending_ = true
    stopping/Resource_? := is-entered ? sm-resources_ : null
    closing/Resource_? := null
    next/Resource_? := null
    failure/any := null
    end/int? := null
    while true:
      try:
        while stopping:
          // Stopping can unlink the resource.
          next = stopping.sm-next_
          sm-retry_: stopping.stop root
          stopping = next
        if not sm-is-done_:
          // The cleanup of a task might have changed the list.
          closing = sm-resources_
          next = closing
          sm-resources_ = DONE_
          if is-entered: leave
        while closing:
          next = closing.sm-next_
          sm-retry_: closing.close
          closing = next
        break
      finally: | is-exception exception |
        if is-exception:
          if sm-is-memory-error_ exception.value:
            now := Time.monotonic-us
            if not end: end = now + SM-MAX-WAIT-US_
            if now < end:
              sm-let-others-run_
              continue
          failure = exception
          if stopping: stopping = next
          else: closing = next
          end = null
          continue
    if failure: rethrow failure.value failure.trace

/** Where tasks wait for a machine that is busy. */
monitor Gate_:
  // The tasks in $acquire, in the order in which they came. For example, timers must not overtake
  // each other. The SDK doesn't wake the tasks of a monitor in any specific order.
  first_/Waiter_? := null
  last_/Waiter_? := null
  /** The number of tasks in $acquire and $wait. */
  waiting_/int := 0

  acquire machine/Machine task/Task -> none:
    waiter := Waiter_
    if last_: last_.next = waiter
    else: first_ = waiter
    last_ = waiter
    waiting_++
    try:
      await:
        while first_.is-done: first_ = first_.next
        (not machine.sm-owner_ and identical first_ waiter) or identical machine.sm-lent-to_ task
    finally:
      // Without memory, a call could fail. The task would then block all others forever.
      waiter.is-done = true
      waiting_--
    // The state of the task's `run` is being left, and the change waits for the task.
    if identical machine.sm-lent-to_ task: throw "STATE_CHANGED"
    machine.sm-owner_ = task

  /** Lets the tasks that wait look at the machine again. */
  notify -> none:

  wait machine/Machine task/Task deadline/int? [condition] -> bool:
    waiting_++
    try:
      if not deadline:
        await: check_ machine task condition
        return true
      // The monitor doesn't look at the condition if the deadline has already passed.
      if check_ machine task condition: return true
      if (try-await --deadline=deadline: check_ machine task condition): return true
      // The timeout of the task might have been earlier.
      if Time.monotonic-us < deadline: throw DEADLINE-EXCEEDED-ERROR
      return false
    finally:
      waiting_--

  check_ machine/Machine task/Task [condition] -> bool:
    if identical machine.sm-lent-to_ task: return true
    if machine.sm-owner_: return false
    machine.sm-owner_ = task
    result := false
    try:
      if condition.call: result = true
    finally:
      if not result: machine.sm-owner_ = null
    return result

/** A task in $Gate_.acquire. */
class Waiter_:
  next/Waiter_? := null
  is-done/bool := false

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

  /**
  Runs the $code, and everything that must happen afterwards.

  Without memory, not even a call is sure to work, as it might need a larger stack. So
    the `finally` only notes what happened, and the loop goes on with the next step.
  */
  run_ state/State code/Lambda -> none:
    if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0  // Never true.
    exception/any := null
    is-started := false
    is-handled := false
    is-asked := false
    end/int? := null
    while true:
      try:
        if not is-started:
          is-started = true
          // The state might be left before the task starts.
          if not is-stopped_: code.call
        if exception and not is-asked:
          if is-stopped_:
            // The machine has already left the state, or is about to. So there is nothing to handle.
            is-handled = true
          else if state.is-active:
            // Changing the state doesn't wait for this task.
            critical-do --no-respect-deadline:
              state.event: is-handled = state.sm-machine_.sm-handle-failure_ state exception.value
          is-asked = true
        state.sm-unlink_ this
        critical-do --no-respect-deadline: if not done_.has-value: done_.set null
        break
      finally: | is-exception thrown |
        if is-exception:
          if not exception:
            exception = thrown
          else if not is-asked and state.is-active and not is-stopped_ and not sm-is-memory-error_ thrown.value:
            // The exception of `failed`.
            exception = thrown
            is-asked = true
          now := Time.monotonic-us
          if not end: end = now + SM-MAX-WAIT-US_
          if now < end:
            sm-let-others-run_
            continue
    if exception and not is-handled: rethrow exception.value exception.trace

  stop machine/Machine -> none:
    is-stopped_ = true
    task_.cancel
    if done_.has-value: return
    // The code itself changed the state: it can't wait for its own end.
    if identical task_ Task.current: return
    // Wait for the cleanup of the code. If it calls the machine, it must not wait
    //   for this event.
    machine.sm-lent-to_ = task_
    // In a critical section, the task doesn't notice the cancelation.
    if machine.sm-gate_: machine.sm-gate_.notify
    try:
      sm-retry_: done_.get
    finally:
      machine.sm-lent-to_ = null

/** A second state machine inside of a state, as returned by $State.region. */
interface Region:
  /**
  The current state of the region, or null if the state with the region was left.

  Must be used in $Machine.event, like $Machine.current.
  */
  current -> State?

class Region_ extends Machine implements Region:
  /** Null until the first state is entered. Until then, $State.region throws the exceptions. */
  sm-host_/State? := null
  root_/Machine
  resource_/RegionResource_? := null
  sm-is-pending_/bool := false
  sm-pending-link_/Region_? := null

  constructor .root_ next/Resource_?:
    resource_ = RegionResource_ this next

  sm-root_ -> Machine: return root_

  current -> State?:
    if not identical root_.sm-owner_ Task.current: throw "NOT_IN_EVENT"
    return sm-state_

  sm-become_ next/State -> none:
    super next
    sm-add-pending_

  sm-add-pending_ -> none:
    if sm-is-pending_: return
    sm-is-pending_ = true
    sm-pending-link_ = root_.sm-pending_
    root_.sm-pending_ = this

  /** Enters the first state. Not at the end of the event, but immediately. */
  sm-become-now_ next/State -> none:
    sm-check-next_ next
    next.sm-claim_
    sm-next_ = next
    was-finishing := root_.sm-is-finishing_
    root_.sm-is-finishing_ = true
    try:
      failure/any := null
      critical-do --no-respect-deadline: failure = sm-finish-changes_
      if failure: rethrow failure.value failure.trace
    finally:
      root_.sm-is-finishing_ = was-finishing

  sm-stop_ -> none:
    try:
      sm-drop-next_
    finally:
      sm-leave-all_

class RegionResource_ extends Resource_:
  region_/Region_
  constructor .region_ next/Resource_?: super next
  stop machine/Machine -> none: region_.sm-stop_

/** A timer of a state, as returned by $State.after. */
interface Timeout:
  /** Whether the timer runs, or its code waits for the current event. */
  is-active -> bool

  /** Stops the timer. Does nothing if it is already done. */
  cancel -> none

  /**
  Starts the timer again with the given time, also if it is already done.

  Throws "STATE_CHANGED" if the state was left.
  */
  restart --h/int=0 --m/int=0 --s/int=0 --ms/int=0 --us/int=0 -> none

class Timer_ extends Resource_ implements Timeout:
  sm-state_/State
  code_/Lambda
  timers_/Timers_
  deadline_/int := 0
  /** The position in the heap, or -1. */
  index_/int := -1
  is-active/bool := false

  constructor .sm-state_ .code_ .timers_: super null

  restart --h/int=0 --m/int=0 --s/int=0 --ms/int=0 --us/int=0 -> none:
    us += ((h * 60 + m) * 60 + s) * 1_000_000 + ms * 1_000
    state := sm-state_
    // Can be repeated at any point.
    sm-retry_: state.event:
      if is-active:
        timers_.remove this
      else:
        if state.sm-is-done_ or state.sm-is-ending_: throw "STATE_CHANGED"
        sm-next_ = state.sm-resources_
        state.sm-resources_ = this
        is-active = true
      deadline_ = Time.monotonic-us + us
      timers_.add this

  stop machine/Machine -> none:
    is-active = false
    timers_.remove this

  cancel -> none:
    if not is-active: return
    is-active = false
    timers_.remove this
    // A state that lives long must not collect timers.
    sm-state_.sm-unlink_ this

  /** Called by the task of the timers, after the timer was removed from the heap. */
  fire -> none:
    if not is-active: return
    // The code might wait, and the state might be left in the meantime.
    catch --unwind=(: not (it == "STATE_CHANGED" and not sm-state_.is-active)):
      sm-retry_: sm-state_.machine.event:
        // While waiting for the machine, the timer might have been stopped, or
        //   restarted. In the latter case it is in the heap again.
        if is-active and index_ < 0:
          try:
            code_.call
          finally: | is-exception exception |
            if not is-exception or not sm-is-memory-error_ exception.value:
              // The code might have restarted the timer.
              if index_ < 0:
                is-active = false
                sm-state_.sm-unlink_ this
            if is-exception and not sm-is-memory-error_ exception.value:
              // The code might have left the state, or stopped the machine.
              machine := sm-state_.sm-machine_
              if machine and machine.sm-handle-failure_ sm-state_ exception.value: return

timers_/Timers_ ::= Timers_ --no-background
background-timers_/Timers_ ::= Timers_ --background

/**
The timers of all machines that keep the program alive, or all others.

A heap, with one task that only exists while there are timers. The heap needs
  no lock, as tasks only switch when they wait. The task is only woken if there is
  an earlier timer, or none at all. If the first timer is removed, then the task
  wakes up at that time, and goes on waiting.
*/
class Timers_:
  is-background_/bool
  heap_/List := []
  task_/Task? := null
  signal_/Signal_ ::= Signal_
  is-changed_/bool := false
  /** The time at which the task wakes up. */
  wakeup_/int := 0

  constructor --background/bool: is-background_ = background

  add timer/Timer_ -> none:
    index := heap_.size
    heap_.add timer
    timer.index_ = index
    move-up_ index
    if timer.index_ == 0 and timer.deadline_ < wakeup_: wake_
    start_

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
    // The program must be able to end.
    if heap_.is-empty: wake_

  /** Starts a task, if there is none that waits. */
  start_ -> none:
    if not task_ and not heap_.is-empty:
      task_ = task --name="State timers" --background=is-background_:: run_

  wake_ -> none:
    if is-changed_: return
    is-changed_ = true
    sm-retry_: critical-do --no-respect-deadline: signal_.notify

  /**
  Waits for the timers, and calls their code.

  While this task calls the code of a timer, another task waits for the other timers, so that
    slow code doesn't delay them. If there are no other timers, or not enough memory, then
    there is no other task.
  */
  run_ -> none:
    if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0  // Never true.
    self := Task.current
    due/Timer_? := null
    // Until when to try to call the code of the timer.
    end/int? := null
    while true:
      try:
        if due:
          due.fire
          due = null
          end = null
        if task_ and not identical task_ self: return
        task_ = self
        is-changed_ = false
        if heap_.is-empty:
          task_ = null
          return
        first/Timer_ := heap_[0]
        if first.deadline_ <= Time.monotonic-us:
          due = first
          remove first
          task_ = null
          start_
        else:
          wakeup_ = first.deadline_
          signal_.wait --deadline=wakeup_: is-changed_
      finally: | is-exception exception |
        if is-exception and sm-is-memory-error_ exception.value:
          now := Time.monotonic-us
          if due and not end: end = now + SM-MAX-WAIT-US_
          // Never gives up while it waits, since that would end the program.
          if not due or now < end:
            sm-let-others-run_
            continue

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

/** How long $sm-retry_ waits for memory. */
SM-MAX-WAIT-US_ ::= 5_000_000
/** The number of times that $State.enter is called again, with 10 ms in between. */
SM-MAX-ENTER-ATTEMPTS_ ::= 500

sm-is-memory-error_ failure/any -> bool:
  // There might not be enough stack for `==`. This also compares the contents, and isn't a call.
  return identical failure "OUT_OF_MEMORY"
      or identical failure "ALLOCATION_FAILED"
      or identical failure "MALLOC_FAILED"

/**
Calls the $block, and calls it again if there isn't enough memory.

Waits in between, so that other tasks can release memory. Gives up after a few seconds.
For everything that must not be skipped. The $block must tolerate that an earlier call was
  interrupted.
*/
sm-retry_ [block] -> none:
  if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0  // Never true.
  end/int? := null
  while true:
    try:
      if end: critical-do --no-respect-deadline: sleep --ms=10
      block.call
      return
    finally: | is-exception exception |
      if is-exception and sm-is-memory-error_ exception.value:
        // Not the number of attempts: they are very fast if it isn't even possible to sleep.
        now := Time.monotonic-us
        if not end: end = now + SM-MAX-WAIT-US_
        if now < end:
          sm-let-others-run_
          continue

/**
Calls the $block. If it throws, then closes what the $state owns, unless the state is active.

The block isn't called again, but closing is repeated if there isn't enough memory.
*/
sm-or-discard_ state/State [block] -> any:
  if not Task_.current: sm-reserve-stack_ 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0  // Never true.
  failure/any := null
  end/int? := null
  // Then the state belongs to whoever has claimed it.
  is-claimed := state.sm-claimed-for_ != null
  while true:
    try:
      if not failure: return block.call
      if is-claimed: break
      state.sm-discard_
      break
    finally: | is-exception exception |
      if is-exception:
        if not failure:
          failure = exception
          continue
        now := Time.monotonic-us
        if not end: end = now + SM-MAX-WAIT-US_
        if now < end and sm-is-memory-error_ exception.value:
          sm-let-others-run_
          continue
  rethrow failure.value failure.trace

/**
Reserves stack for code that handles an exception.

If the stack can't grow, because there is no memory, then not even small functions can be called
  there. The interpreter checks at the start of each function whether there is enough stack for
  everything that it pushes, which includes the arguments of this call. If not, then the function
  fails before it has changed anything.
If a handler calls functions that call others, then it can nest two calls to reserve more. But then
  the function itself fails more often. So only do that if its callers can deal with it.
Must be in a branch that is never taken. The SDK does the same with its `reserve-stack_`.
*/
sm-reserve-stack_ -> any
    a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 a21 a22 a23:
  unreachable

/**
Switches to another task, without needing any memory.

Even $yield can fail, because it handles messages first. Without switching to other tasks,
  they could never release any memory.
*/
sm-let-others-run_ -> none:
  self := Task_.current
  next := self.next-running_
  if not identical self next: task-transfer-to_ next false
