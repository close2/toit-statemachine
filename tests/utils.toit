/** Waits until the $condition is true. How long that takes depends on the machine. */
wait-until [condition] -> none:
  with-timeout --ms=20_000:
    while not condition.call: sleep --ms=1
