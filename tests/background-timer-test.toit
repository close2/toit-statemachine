// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be
// found in the package's LICENSE file.

// Tests that timers keep the program alive, unless they run in the background. If the ones in the
// background do as well, then this test runs into the timeout.

import expect show *
import statemachine show *

import .utils

class Simple extends Machine:

class Waiting extends State:
  duration/Duration
  background/bool?
  code/Lambda
  constructor .duration .code --.background=null:
  enter: after --us=duration.in-us --background=background code

main:
  is-background := []
  code := :: is-background.add Task_.current.background
  // Each timer has its own flag, whoever starts the first one.
  task --background:: (Simple).start (Waiting (Duration --ms=5) code)
  yield
  (Simple).start (Waiting (Duration --ms=10) code)
  (Simple).start (Waiting (Duration --ms=15) --background code)
  wait-until: is-background.size == 3
  expect-equals [true, false, true] is-background
  (Simple).start (Waiting (Duration --h=1) --background:: throw "UNREACHABLE")
  print "done"
