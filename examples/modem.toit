// A modem that connects in the background, tries again, and closes everything
//   when its state changes.

import statemachine show *

class Link:
  send data/string -> none: print "sending: $data"
  close -> none: print "link closed"

class Modem extends Machine:
  constructor: start Offline

  connect -> none: event: state_.connect
  send data/string -> none: event: state_.send data
  close -> none: event: state_.close

  /** Waits until the modem is online. */
  wait -> none: await: current is Online

  state_ -> ModemState: return current as ModemState

abstract class ModemState extends State:
  connect -> none:
  send data/string -> none: throw "OFFLINE"
  close -> none: become Offline

class Offline extends ModemState:
  connect: become (Connecting --attempt=1)

class Connecting extends ModemState:
  attempt/int
  constructor --.attempt:

  enter:
    print "attempt $attempt"
    run::
      // Canceled when the state is left.
      sleep --ms=50
      if attempt < 3: become (Connecting --attempt=(attempt + 1))
      else: become (Online Link)
    after --s=30:: become Offline

class Online extends ModemState:
  link/Link
  // The link is closed when the state is left, or if it is never entered.
  constructor .link: own link

  send data: link.send data

main:
  modem := Modem
  modem.connect
  with-timeout --ms=5_000: modem.wait
  modem.send "hello"
  modem.close
  print (catch: modem.send "too late")
