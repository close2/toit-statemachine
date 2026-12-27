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
  since/Time
  constructor .since:
  is-open: return true
  enter:
    print "light on"
    after --ms=200:: become Closed
  leave: print "light off after $(since.to-now.in-ms / 100 * 100) ms"
  close: become Closed

main:
  door := Door
  door.open
  print door.is-open
  door.close
  print door.is-open
  door.open
  sleep --ms=300
  print door.is-open
  failure := catch: door.close; door.open; door.open
  print failure
