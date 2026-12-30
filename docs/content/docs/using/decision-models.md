---
title: "Decision models"
weight: 5
---

# Decision models

A decision model picks one option from a list you define. It suits tasks such as
screening abstracts, coding passages against a codebook, or routing records, where you
want a label for each item and no written answer.

| Option | Availability | Use it for |
|---|---|---|
| Qwen4-35B-A3B with reasoning off | Always on | Most jobs. It is accurate and quick, and needs no setup. |
| Qwen4-35B-A3B with reasoning on | Always on | Harder decisions. It is more accurate and slower. |
| Nemotron 3.5 Decision 8B | Always on | Large batches, or when you need a probability for each option. |

Nemotron 3.5 Decision is our default dedicated decision model. In our tests it had about
the same accuracy as Qwen4 with reasoning off and handled several times as many decisions
per second. Any model may be stopped at times; see
[model availability]({{< relref "llm-api#model-availability" >}}).

Label a sample by hand and check any model against it before you rely on its labels.

## Qwen4 with reasoning off

Set `reasoning_effort` to `"none"`, and use a JSON schema so that the reply can only be one
of your options. Without the schema, the model sometimes adds an explanation.

```python
import json, os
from concurrent.futures import ThreadPoolExecutor
from openai import OpenAI

client = OpenAI(base_url="https://vllm-nimbus.carlboettiger.info/v1",
                api_key=os.environ["API_KEY"])
model = client.models.list().data[0].id

criteria = {
    "supports": "The passage reports evidence that marine reserves increase fish biomass.",
    "contradicts": "The passage reports evidence against that claim.",
    "unrelated": "The passage does not address the claim.",
}
options = "\n".join(f"- {name}: {meaning}" for name, meaning in criteria.items())
schema = {
    "type": "object",
    "properties": {"choice": {"type": "string", "enum": list(criteria)}},
    "required": ["choice"],
    "additionalProperties": False,
}

def decide(passage):
    reply = client.chat.completions.create(
        model=model,
        reasoning_effort="none",
        temperature=0,
        max_tokens=50,
        messages=[
            {"role": "system",
             "content": f"Choose the one option that fits the passage.\n\n{options}"},
            {"role": "user", "content": passage},
        ],
        response_format={"type": "json_schema", "json_schema": {
            "name": "decision", "strict": True, "schema": schema}},
    )
    return json.loads(reply.choices[0].message.content)["choice"]

passages = [
    "Fish biomass inside the reserve was 4.5 times higher than at fished sites.",
    "Ten years after closure, fish biomass did not differ from fished sites.",
    "We sequenced the genome of a freshwater snail.",
]
with ThreadPoolExecutor(4) as pool:
    print(list(pool.map(decide, passages)))
# ['supports', 'contradicts', 'unrelated']
```

Give the options by name, as above. With lettered options (A, B, C), Qwen4 tends to favour a
position in the list whatever the options say. To check your own prompt, reverse the order of
the options on a sample and see whether the answers change.

Keep to about four requests at a time, because the endpoint is shared. For harder
decisions, remove `reasoning_effort` and raise `max_tokens` to a few thousand, since
the model's thinking counts toward that limit.

## Nemotron 3.5 Decision

Nemotron takes the passage, the question and the options as separate fields, and returns a
probability for each option. It uses the `/v1/systemone` protocol, which the OpenAI client
does not cover. It is served from `vllm-nimbus3`. Do not send it chat requests, because its
replies to them are meaningless.

```python
import os, requests

reply = requests.post(
    "https://vllm-nimbus3.carlboettiger.info/v1/systemone",
    headers={"Authorization": f"Bearer {os.environ['API_KEY']}"},
    json={
        "model": "nemotron-3.5-decision",
        "state": "Fish biomass inside the reserve was 4.5 times higher than at fished sites.",
        "questions": {"claim": {
            "type": "choice",
            "instructions": "How does the passage bear on the claim?",
            "criteria": {
                "supports": "It reports evidence that marine reserves increase fish biomass.",
                "contradicts": "It reports evidence against that claim.",
                "unrelated": "It does not address the claim.",
            },
        }},
    },
    timeout=60,
)
reply.raise_for_status()
answer = reply.json()["answers"]["claim"]
print(answer["choice"], answer["probabilities"])
```

Use the probabilities to pick out uncertain items for a person to read.
