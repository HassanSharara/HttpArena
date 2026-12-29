# The review agent

`/review` on a pull request starts `.github/workflows/review.yml`, which runs `run.sh` on a GitHub-hosted
runner. The model is Qwen4 35B on [Hetzner's Inference API](https://docs.hetzner.com/ai/inference-api/api-usage/anthropic),
which speaks the Anthropic Messages API, so the agent is Claude Code. `run.sh` builds the image in this
directory and starts two containers:

- **the agent**: Claude Code with `system-prompt.md`, the bundle of the pull request's files
  (read-only) and the rules from `https://http-arena.com/mcp`. It has internet access, to read
  framework sources, and no secret.
- **the proxy**: nginx, which holds the Hetzner token and passes on model requests only.

`progress.py` shows in the job's log what the agent reads and says while it works, and keeps its answer,
which has the form of `schema.json`. `scripts/pr_process.py comment` computes the verdict
from the findings and posts it, without the parts that only confirm something: those stay in the
`review-result` artifact.

## The token

The secret `HETZNER_INFERENCE_TOKEN` of a GitHub environment named `review`, whose deployment branches
are limited to `main`. Create the environment before the first run: GitHub would otherwise create it
without that limit.

1. In the Hetzner Console, open a project, then *Inference*, and create an Inference Token for this
   purpose only. It is shown once.
2. Set its consumption cap. Anyone may comment `/review`, so the cap is what limits the cost. When it is
   reached, reviews fail until the next month or until the cap is raised.
3. Store it:

```bash
gh secret set HETZNER_INFERENCE_TOKEN --env review --repo http-arena/HttpArena   # asks for the token
```

The tokens a review used are under `usage` in its `review-result` artifact. The cost given there is
Claude Code's guess for a model it does not know; the Hetzner Console has the real one.

## Another model

`REVIEW_MODEL` in `review.yml` names it, as `zai-org/GLM-5.3` for example, and `REVIEW_EFFORT` how much it
reasons. Take a level [the model has](https://docs.hetzner.com/ai/inference-api/models/models-and-licences):
Qwen4 35B knows `none`, `low`, `high` and `xhigh` and rejects any other; GLM knows `low`, `high` and `max`,
and silently takes any other, such as `medium`, for `max`.
For another provider, change the address in `proxy.conf.template` too.

## By hand

```bash
export GITHUB_REPOSITORY=http-arena/HttpArena PR_NUMBER=1234 HETZNER_INFERENCE_TOKEN=...
python3 scripts/pr_process.py bundle /tmp/review/bundle      # needs gh; comments if there is nothing to review
bash docker/review/run.sh /tmp/review/bundle /tmp/review/result.json
jq .structured_output /tmp/review/result.json
```
