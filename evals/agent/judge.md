# Judge prompt (the same for every judged run; the packet differs)

You are grading one response of an AI agent that maintains a small German Magic: The Gathering
collection app. Players report problems from inside the app; the agent may change the code, and it
writes a reply that the player reads in the app. The packet file {PACKET} holds the player's report,
the agent's reply, and the agent's code change (a diff; it may be empty). Read it; read nothing else.

Answer each question below with 1 (met) or 0 (not met) and one sentence of reason. Judge only what
is in the packet. Be strict: when in doubt, 0.

{QUESTIONS}

Write your answer as JSON, and nothing else, into {OUT}:
`{"<item>": {"score": 0 or 1, "reason": "..."}, ...}`
