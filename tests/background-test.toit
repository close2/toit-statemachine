// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

// Tests that a background task of a state doesn't keep the program alive.
// Otherwise this test runs into the timeout.

import expect show *
import statemachine show *

class Simple extends Machine:

class Serving extends State:
  is-running := false
  enter:
    run --background::
      is-running = true
      sleep --ms=3_600_000

main:
  serving := Serving
  simple := Simple
  simple.start serving
  sleep --ms=5
  expect serving.is-running
  print "done"
