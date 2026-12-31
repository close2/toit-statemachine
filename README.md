# statemachine

State machines for Toit. Every state is a class. Fields, tasks, timers and resources belong to a state, and are
gone when the machine leaves it.

```toit
import statemachine show *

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
  since/Time                        // Only exists while the door is open.
  constructor .since:
  is-open: return true
  enter: after --s=30:: become Closed
  close: become Closed
```

Users of the class just call methods: `door.open`. See [`examples`](examples) for complete programs.

Install it with `toit pkg install github.com/close2/toit-statemachine`.

## The mistakes it prevents

| Mistake | With this package |
|---|---|
| A field is still set from the last time | It belongs to the state, and every stay in a state has a new object. |
| A forgotten check of the state | Every state has its own methods. The compiler reports missing `abstract` ones. |
| A timer or a task that isn't stopped | `after` and `run` end with the state. |
| A second task calls a method in the middle of a change | One event at a time, as in a monitor. |
| Code that waited, and continues in the wrong state | `become`, `event` and `await` of a state that was left throw `STATE_CHANGED`. |
| A connection that is never closed, because another event was faster | `own`: the state closes it, even if the state is never entered. |

## Events

- **`event: ...`** in a `Machine` runs the block as one event. Other tasks wait. A call from inside of an event
  belongs to that event, so there is no deadlock if the machine calls itself.
- Every method that uses `current` must be an event. Otherwise `current` throws `NOT_IN_EVENT`, also if only
  one task uses the machine.
- **`await: condition`** waits, and lets other events run in the meantime. With `--deadline`, it returns false if
  the time is up.
- If two machines call each other from inside of events, always do it in the same order. As with monitors, two
  tasks could otherwise wait for each other forever.

## Changing the state

- **`become next`** changes the state when the event is done. The code after it still runs, in the old state.
- If the event throws, the state doesn't change.
- `leave` is called first, then `enter`. Neither is interrupted by timeouts or cancelation, and the change
  is completed even if one of them throws.
- `enter` can call `become`.

## What a state can have

| | |
|---|---|
| `run:: ...` | A task. It is canceled when the state is left, and `leave` waits for its cleanup. With `--background` it doesn't keep the program alive. |
| `after --ms=500:: ...` | A timer. It needs no task while it waits. Returns a `Timeout` with `cancel` and `restart`. Can also have `--background`. |
| `own resource` | Closes the resource after `leave`, or if the state is never entered. |
| `release resource` | Gives up the ownership, to pass the resource to the next state: `become (Paused (release link))`. |
| `region initial` | A second state machine inside of this state, see below. |

Code in `run` isn't an event. Use `event: ...` of the state for anything that touches the machine or the state.

## Outer states

A state can be inside of an outer state. Changes between inner states with the same outer state object neither
leave it nor touch its fields.

```toit
class Online extends State:
  link/Link
  constructor .link: own link

class Idle extends State:
  outer/Online                      // Overrides the getter `outer` of State.
  constructor .outer:
  send data: become (Sending outer data)
```

`become outer` leaves the inner states, and stays in the outer state.

## Regions

A region is for things that are independent of each other. This connection is idle or sending. At the same time
it has data that must be acknowledged, or not:

```toit
class Online extends State:
  acknowledgments/Region? := null
  enter: acknowledgments = region NothingPending

class NothingPending extends State:

class Pending extends State:
  enter: after --ms=200:: become NothingPending
```

The region shares the events with the machine. `become` in a state of the region changes only the region, and
all its states are left before the state that contains it.

## Things to know

- A member of your class with the same name as an internal one of this package overrides it. The internal ones
  start with `sm-`.
- States are objects. Give a new one to `become` each time. Otherwise it throws `STATE_REUSED`.
- If the code of `enter`, `run` or `after` throws, then the machine calls `failed exception` of the state. Override it,
  typically in an outer state, or in the state that contains a region, to change to a state for failures, and return
  true. Otherwise an exception of `run` or `after` ends the program, as in every task, and an exception of `enter` is
  thrown by the event that changed the state.
- If the code of `run` throws while its state is being left, for example because the connection is gone, then the task
  just ends. This is also the case if the code changes the state, and `enter` of the next state throws. So override
  `failed` of the next state if its `enter` can throw.
- `enter`, `leave` and `failed` can't `await` anything, since they are part of a change. The same is true for the rest of
  an event after `become`: the state only changes at the end of the event. `stop` doesn't work after `become`
  (also the one of a region) and in `leave`, either. They throw `ALREADY_CHANGING_STATE`.
- The machine keeps working if the memory runs out for a while: it repeats its own steps. If `enter` runs out of memory,
  then everything that it has added is ended, and it is called again. The code of `after` is called again, too. The code
  of `run` and `leave` isn't.
- The SDK ends the program if a task starts or ends without any memory. So `run` isn't safe then. All timers with
  `--background` share one task, and all others share another one. These tasks end with their last timer. If that
  matters, then use `--background` for all timers, and keep a long one running, for example with
  `after --h=1000 --background:: null` in a machine that is never stopped.
- Without any memory, not even a call is sure to work. If `become` itself can't be called for that reason, then nobody
  closes what the next state owns. If that matters, then call it again: if the state was already closed, then the second
  call throws `STATE_REUSED`.

## Cost

Measured with [`bench/bench.toit`](bench/bench.toit) on a 64-bit host (`-O2`, best of five runs):

| | class | `monitor` | `Machine` |
|---|---|---|---|
| Memory for each object | 24 B | 64 B | 144 B |
| ... that waits with `after` | - | - | 242 B |
| ... that waits with `run` | - | - | 1,746 B |
| A call that doesn't change the state | 23 ns | 0.23 µs | 0.20 µs |
| A call that changes the state | 25 ns | 0.26 µs | 2.8 µs |
| ... with a timer that is stopped, and started again | - | - | 7.6 µs |

Prefer `after` to `run` if a state only waits.
