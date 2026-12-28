# Benchmarks

Both need [uv](https://docs.astral.sh/uv/) and `swift build -c release`. Every run makes new random files and checks every answer.

- `retrieval.py`: finding and reading, against `fd`, `find`, `cat`, `textutil` and Python libraries. It exits with an error if uview gives a wrong or stale answer.
- `agent_tasks.py`: Claude Code answering questions about files, with and without uview. It uses your Claude account.
