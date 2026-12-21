---
name: my-workflow
display_name: "My Workflow"
description: What this workflow does.
---

## Inputs
- topic: Topic (required)
- audience: Audience

## Step: Understand
specialist: researcher
role: reader
from_inputs: topic, audience
Lock the topic, audience, and angle.
-> brief (Project Brief) [brief.md]

## Step: Draft
specialist: writer
from: Understand
Draft the document from the brief.
-> draft (Draft) [draft.md]

## Step: Review
type: gate
specialist: reviewer
from: Draft
Check quality; PASS or REVISE.
if REVISE -> Draft
-> verdict (Review Verdict)

## Step: Publish
specialist: writer
from: Review
Apply accepted edits, output the final document.
-> report (Final Document) [report.md]

## Deliverable
Final published document
assets: report.md
