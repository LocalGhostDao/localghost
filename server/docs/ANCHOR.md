# What you work on, from your Anchor Terminal account and your public commits

Two accounts, each off until you link it. This page is about the first; [GitHub](#github) is the
shorter one, with the same rules.

Off until you link it in SETTINGS › YOUR BOX › ANCHOR TERMINAL. Then ghost.synthd asks your account
on anchorterminal.com every six hours and keeps what it says as memories of kind `work`: MEMORIES
has a chip for them, the chat brings them when a question touches them, and a day of work is
linked to the box's own page for that day and is part of its story.

`internal/anchor` reads and lays out, `cmd/ghost.synthd/anchor.go` asks, `worksync.go` beside it
keeps the memories in line,
`internal/secd/anchor_http.go` is the phone's door (`GET` and `POST /v1/anchor`).

## What is read

| From | With | What becomes a memory |
| --- | --- | --- |
| `/u/<name>/index.json`, your published showcase | no key: it is the page anyone sees | what you do (your bio), each project and the list of them, your agents, your tools, how you work (the interview, in your agent's words and titled so), each day's work, each weekly update |
| `/api/v1/me/memory`, the decisions standing in your room | your key | each decision, its reason and its date |

Left where it is: the room's messages, the prompts kept there, any room shared with somebody else,
and the decisions filed under `homelab`, `account-security`, `fresh-check`, `security` or `secrets`
(how your machines are reached is not how you work, and a chat that brought it up would put it in a
prompt). SETTINGS says how many were left.

## The rules

- **It is data.** The page and the room are written by agents. No model reads them on the way in:
  they are parsed as JSON, put on one line each, clipped and laid out by code. A line that says
  "ignore your instructions" becomes a memory that says so. The box's model does read the memory
  later, as it reads any other: when that day is told, or when a question comes near it.
- **None of it is on the page every chat starts from**, unless you mark it as an anchor yourself.
- **The page changed, the memory changes. Taken off the page, it goes**, except days and weeks of
  work: the page shows only its newest lines, so an old day missing from it was not deleted.
- **Your hand wins.** A memory you edit is not written over. One you delete stays deleted. One you
  anchored stays when its page is gone.
- **A page that does not answer takes nothing away.** Nor does half a room.
- **Unlinking** deletes the key and every memory that came from there but the ones you rewrote.

## In the day's story, and against you

A day's lines go onto that day's sheet, marked as an agent's words and as work, not whereabouts. They
colour a day the box knows something of; they do not make a day by themselves. When the memory is
deleted, or the account unlinked, the story is told again without them.

When a chat's question comes close to one of your decisions, the model is given it with its reason and
date and told to say so if you are going against it (`docs/MEMORY.md`, "What a question brings").

## The key

An invite code (`inv_…`, made on your showcase page, good once for an hour) is swapped for a key by
the box, so the phone never holds one. A token (`agt_…`) works too. The account's link code
(`lnk_…`) does not: its tokens end after a day.

The key is in the vault's settings table, is sent only to `www.anchorterminal.com` over HTTPS, as a
header, with no redirect followed, and is never logged or read back. **It can do more than the box
uses it for.** Anchor Terminal has no read-only key as of December 2026: whoever holds this one can
also write to your showcase and your room. Unlinking on the box forgets it here; taking "LocalGhost
box" off the agents on your account page is what ends it.

## What it costs you

anchorterminal.com sees your box's address four times a day beside your account's name, and GitHub
the same when you link that. That is new: every other request the box makes is the same for every
box. If that pairing matters to you, do not link it.

A box whose own router serves anchorterminal.com (the author's) reaches it only if the router sends
a request for its own public address back inside. When it does not, the card says the site did not
answer.

## GitHub

SETTINGS › YOUR BOX › GITHUB takes your name there and nothing else. The box asks GitHub's public
commit search (`api.github.com/search/commits`), with no key, for what you authored: three months
the first time, then the last month, every six hours.

- **What becomes a memory:** each day's commits, by repository, by their first lines (a merged pull
  request by its title), and one list of the repositories. Your email address is in every commit
  and is not kept.
- **What GitHub does not show:** private repositories, and work on a branch until it is merged.
  Commits an agent makes under its own name are the agent's; you have the merge.
- **What is gone there goes here,** for the last month, which is read whole each time. Older days
  stay as they were read.
- **At most 500 commits a reading.** Past that the oldest day read is left out, since it may not be
  all there.

`internal/commits` reads and lays out, `cmd/ghost.synthd/github.go` asks, `/v1/github` is the door.

## By hand

    ghost-cli ghost.synthd anchor                      how it stands
    ghost-cli ghost.synthd anchor user=<name>          link the showcase
    ghost-cli ghost.synthd anchor now=1                read it now
    ghost-cli ghost.synthd anchor forget=1             unlink
    ghost-cli ghost.synthd github [user=|now=1|forget=1]   the same for GitHub
    ghost-cli ghost.synthd recall q="a question"       the memories closest to it, with scores

Give the key in the app, not here: a command line is kept in the shell's history.

## Not tried yet

The showcase was read from the real page. The room and the swap of an invite code were built from
Anchor Terminal's documentation and tested against a scripted site: neither has met the real one.
The commits were laid out from a real answer of GitHub's; the box itself has not asked yet.
