# Results

Each benchmark run creates a folder `results/<timestamp>_<label>/` containing:

| File | What it is |
|---|---|
| `summary.json` | Settings and metrics for every concurrency level (written by `bench/bench_openai.py`) |
| `sysinfo.txt` | GPU, ROCm, engine and image versions at the time of the run |
| `notes.md` (optional) | Anything worth remembering: flags changed, errors seen, observations |

`SUMMARY.md` in this folder is regenerated from all runs with `python3 bench/summarize.py`.

## notes.md template

```markdown
# <label>

- Engine / version:
- Model / precision:
- Server flags changed from the preset:
- Observations:
- Problems and fixes:
```
