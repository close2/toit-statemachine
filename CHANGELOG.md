# Changelog

## v1.0.0

First version:

- Machines, states with `enter` and `leave`, and outer states.
- Tasks (`run`) and timers (`after`), which can run in the background.
- Owned resources (`own`, `release`) and regions.
- `await`, optionally with a `--deadline`.
- `State.failed` handles exceptions of `enter`, `run` and `after`.
- State machines survive when the memory runs out for a while.
