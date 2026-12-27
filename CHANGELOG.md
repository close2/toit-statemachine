# Changelog

## Unreleased

- A state can be left while its task waits in `await`. Before, both waited for each other forever.
- `run --background` for tasks that don't keep the program alive.

## v1.0.0

First version: machines, states with `enter` and `leave`, outer states, tasks (`run`), timers (`after`),
owned resources (`own`, `release`) and regions.
