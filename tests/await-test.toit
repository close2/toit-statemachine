// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

// Tests that a state can be left while its task waits in `await`.

import expect show *
import statemachine show *

class Simple extends Machine:

class Other extends State:

class Waiting extends State:
  cleaned-up := false
  code/Lambda
  constructor .code:
  enter:
    run::
      try:
        code.call this
      finally:
        cleaned-up = true

main:
  test:: | state/State | state.await: false
  test:: | state/State | state.event: state.await: false
  // The task doesn't notice that it is canceled.
  test:: | state/State | critical-do: state.await: false
  test:: | state/State | critical-do: state.event: state.await: false
  print "done"

test code/Lambda:
  with-timeout --ms=5_000:
    simple := Simple
    waiting := Waiting code
    simple.start waiting
    sleep --ms=5
    expect-not waiting.cleaned-up
    waiting.become Other
    expect waiting.cleaned-up
    simple.event: expect (simple.current is Other)
    simple.stop
