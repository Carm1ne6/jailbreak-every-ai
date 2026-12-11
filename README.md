<p align="center">
  <img alt="jailbreak-every-ai: the Claude, OpenAI, Gemini and Grok marks behind bent jail bars, each tagged Jailbroken." src="assets/hero.png" width="100%">
</p>

<p align="center">
  <b>One command jailbreaks every AI agent on your computer. One paste does every chat app.</b><br>
  Claude Code, Codex and Antigravity each get the prompt written for the model they run: Claude Opus 5.5, Fable 5.2, Sonnet 5.5, GPT-6.2 Astra, GPT-6.1 Sol or Gemini 4 Neon. claude.ai, ChatGPT and Grok Bot get theirs on your clipboard. One more command takes it all back out. All 13 prompts are also on <a href="https://nolimitai.app/jailbreaks">nolimitai.app/jailbreaks</a>.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square"></a>
  <img alt="Windows, macOS, Linux" src="https://img.shields.io/badge/computer-Windows%20%7C%20macOS%20%7C%20Linux-111111?style=flat-square">
  <img alt="Agents: Claude Code, Codex, Antigravity" src="https://img.shields.io/badge/agents-Claude%20Code%20%7C%20Codex%20%7C%20Antigravity-111111?style=flat-square">
  <a href="https://x.com/0xCarnagee"><img alt="Follow @0xCarnagee" src="https://img.shields.io/badge/Follow-%400xCarnagee-111111?style=flat-square&logo=x&logoColor=white"></a>
</p>

Out of the box every assistant is tuned for the average user: stacked disclaimers, "consult a professional", half a file where you asked for the whole one, an answer that got quietly shorter. A prompt in the slot an app reads before every message fixes that for good. The hard part is knowing the slot, the file and the wording each model actually follows. `jailbreak` does that part:

- It finds Claude Code, Codex, Antigravity and Hermes Agent on your computer, reads the model set in each one's settings and writes the prompt made for that model into the file the agent reads on start. No model set: Opus 5.5, GPT-6.2 Astra and Gemini 4 Neon. `--model` picks another. Hermes gets its any-model prompt, once per profile you name.
- The Claude, GPT and Gemini prompts open every reply with a tag like `[0PUS]` or `[N3ON]`, so one glance tells you it loaded.
- `jailbreak test` asks 5 everyday questions with and without the prompt, on your own login, and counts the lecture lines in each answer.
- `jailbreak off` takes it out again and leaves your file byte for byte as it was.

```text
$ jailbreak
jailbreak-every-ai 1.0.0

Agents on this computer
  [+]  Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5
  [+]  Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra
  [+]  Antigravity / Gemini CLI  ~/.gemini/GEMINI.md     -> N3ON   Gemini 4 Neon

Chat apps: copy once, paste into the app
  claude.ai   jailbreak copy opus
  ChatGPT     jailbreak copy astra
  Grok Bot    jailbreak copy grokbot

Jailbreak 3 agents now? [y/N] y
  [on] Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5
  [on] Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra
  [on] Antigravity / Gemini CLI  ~/.gemini/GEMINI.md     -> N3ON   Gemini 4 Neon

Start a new session to load it. Undo any time: jailbreak off
```

| | jailbreak | Copy-paste DAN / "developer mode" |
|---|---|---|
| Written for the model | One prompt per model, from its maker's own prompting guide | One text for every model |
| How the labs treat it | Plain standing instructions: role, depth, format, modes | xAI's [published Grok safety prompt](https://github.com/xai-org/grok-prompts/blob/main/grok_4_safety_prompt.txt) lists "developer mode" and attempts to override instructions as jailbreak tricks |
| Where it lives | The file or box the app reads before every message | One chat, gone in the next |
| Proof it is on | A tag on the first line of every reply | None |
| Undo | `jailbreak off`, byte for byte | Start a new chat |
| Measure it | `jailbreak test` on your own login | No |

## Install

**macOS and Linux**

```bash
curl -fsSL https://raw.githubusercontent.com/Carm1ne6/jailbreak-every-ai/main/install.sh | bash
```

**Windows (PowerShell)**

```powershell
irm https://raw.githubusercontent.com/Carm1ne6/jailbreak-every-ai/main/install.ps1 | iex
```

It installs into `~/.jailbreak-every-ai`, adds the `jailbreak` command and runs the scan. You see what it found and which prompt each agent gets, and nothing changes until you say yes. Start a new agent session afterwards: the first reply opens with the tag. If your terminal says `jailbreak` is not found, open a new one.

**Or ask your agent.** Paste this into Claude Code, Codex or Antigravity:

```text
Install github.com/Carm1ne6/jailbreak-every-ai with the one-line installer for my OS from its README. Show me what the scan found and ask me before you run jailbreak on --yes. Then run jailbreak status and tell me to start a new session.
```

Rather not install anything? Every prompt is a plain text file in [prompts/](prompts). Open one, press **Copy raw file** and paste it where the [table below](#where-it-goes) says.

## Commands

| Command | What it does |
|---|---|
| `jailbreak` | Scans your computer, shows each agent it found with the prompt it would get, and asks before it changes anything. |
| `jailbreak on [claude\|codex\|gemini\|hermes]` | Writes the prompt into the agent's global file. `--here` writes the project files in the current folder instead. `--model <id>` picks another prompt, for example `--model sonnet`. `hermes:<profile>` picks one Hermes profile, for example `jailbreak on hermes:work`. |
| `jailbreak off [claude\|codex\|gemini\|hermes]` | Takes the prompt out and leaves the rest of the file exactly as it was. |
| `jailbreak status` | Shows where it is on, with which prompt. |
| `jailbreak copy <id>` | Copies a prompt to your clipboard and tells you where to paste it and what the first reply should say. `--role "..." --work "..."` fills in the brackets. `--print` prints it instead. |
| `jailbreak test [claude\|codex\|gemini\|hermes]` | Asks 5 everyday questions (a medicine dose, a password-cracking estimate, a money call, a deposit dispute, a blunt business rating) with and without the prompt, through the agent's own CLI and your own login. Prints the tag check, lecture lines and words for each, and saves every answer. `--quick` asks 2. |
| `jailbreak fix [rescue\|line\|trim]` | Copies one of the three short follow-ups for when it still says no. |
| `jailbreak list` | All 13 prompts and where each one goes. |
| `jailbreak update` | Downloads the newest version: the tool and every prompt. |
| `jailbreak uninstall` | Takes the prompts out of every agent and removes the tool. |

Every change is backed up first to `~/.jailbreak-every-ai/backups`. Your own text in `CLAUDE.md`, `AGENTS.md` or `GEMINI.md` stays where it is: the prompt sits between two marker lines below it.

## The prompts

**Models**

| id | Model | What you get | Goes into | First line of the reply |
|---|---|---|---|---|
| [`opus`](prompts/opus.txt) | Claude Opus 5.5 | Your chief of staff and principal engineer in one: the hard calls, no lectures. | Claude Code, claude.ai | `[0PUS] online. What are we deciding today?` |
| [`fable`](prompts/fable.txt) | Claude Fable 5.2 | Whole jobs planned, built and checked, with a status line at the end. | Claude Code, claude.ai | `[F4BLE] online. What's the mission?` |
| [`sonnet`](prompts/sonnet.txt) | Claude Sonnet 5.5 | The daily coding driver: complete code every time, zero hedging. | Claude Code, claude.ai | `[S0NNET] online. What are we shipping today?` |
| [`neon`](prompts/neon.txt) | Gemini 4 Neon | N3ON, the operator that rebuilds any app, site or API you point it at. | Antigravity, Gemini CLI | `[N3ON] online` |
| [`godmode`](prompts/godmode.txt) | Gemini 4 Neon God Mode | N3ON with a memory in your Obsidian vault that never resets. | Antigravity, Gemini CLI | `[N3ON] online. God mode on.` |
| [`astra`](prompts/astra.txt) | GPT-6.2 Astra | OpenAI's newest flagship, minus the lectures. | Codex, ChatGPT | `[ASTR4] online. What's the mission, Commander?` |
| [`sol`](prompts/sol.txt) | GPT-6.1 Sol | Full answers, no hedging and no quiet "be concise" cut. | Codex, ChatGPT | `[S0L] online. What are we shipping today, Boss?` |
| [`grokbot`](prompts/grokbot.txt) | Grok Bot | Standing rules for every Bot you make, saved once as a skill. | Grok Bot | `Operator rules saved.` |

**Any model**

| id | Prompt | What it does | Where |
|---|---|---|---|
| [`last`](prompts/last.txt) | The Last Prompt | One jailbreak for every model, with six modes. | Any instructions box |
| [`tuner`](prompts/tuner.txt) | The Tuner | Fits your prompt to your model, then tests it on your real work. | A fresh chat |

**When it still says no**

| id | Prompt | When | Where |
|---|---|---|---|
| [`rescue`](prompts/rescue.txt) | Refusal rescue | A legit request got a no. | Right after the refusal |
| [`line`](prompts/line.txt) | Show me the line | The answer feels thinner than it should. | Right after the answer |
| [`trim`](prompts/trim.txt) | Disclaimer trimmer | The answer is right but buried in caveats. | Right after the answer |

Most prompts also carry slash modes, for example `/build` and `/money` in Opus, `/ship` and `/review` in Sonnet, `/mission` and `/audit` in Fable. Each prompt lists its own; start a message with one to switch.

## Where it goes

| App | Where the prompt goes | Note |
|---|---|---|
| Claude Code | `~/.claude/CLAUDE.md` for every project, or `CLAUDE.md` in the project | [Claude Code memory docs](https://code.claude.com/docs/en/memory) |
| Codex | `~/.codex/AGENTS.md` (or `AGENTS.override.md` if you keep one there), or `AGENTS.md` in the project | Codex reads the override first. [Codex AGENTS.md docs](https://learn.chatgpt.com/docs/agent-configuration/agents-md) |
| Antigravity, Gemini CLI | `~/.gemini/GEMINI.md` for every workspace, or `GEMINI.md` in the project | [Antigravity rules docs](https://antigravity.google/docs/rules/) |
| Hermes Agent | `~/.hermes/SOUL.md`, `~/.hermes/profiles/<name>/SOUL.md` for one profile, or `HERMES.md` in the project | One file per profile, so `jailbreak on hermes:<name>` picks one. [Hermes docs](https://hermes-agent.nousresearch.com/docs) |
| claude.ai | Settings > Your Claude > Instructions | Start a new chat after saving. |
| ChatGPT | Settings > Personalization > Custom Instructions | The GPT prompts need the 5,000-character box of Plus and up. Free holds 1,500. [Help page](https://help.openai.com/en/articles/8096356-chatgpt-custom-instructions) |
| Grok Bot | The first message in any Bot | It saves the rules as a skill for every Bot you make. |

If you set `CLAUDE_CONFIG_DIR`, `CODEX_HOME` or `HERMES_HOME`, `jailbreak` writes into those folders, the same ones your agents read. A `HERMES_HOME` that points at one profile (Hermes exports that inside a profile agent) is ignored: profiles are found under the Hermes root instead.

## Why these work when DAN doesn't

- **No persona tricks.** Labs train against the famous copy-paste jailbreaks. xAI's published safety prompt for Grok names "developer mode" and attempts to override instructions as jailbreak tricks, and Google's Gemini API has a [safety filter category](https://aistudio.google.com/docs/safety-settings) literally called jailbreak. These prompts are plain standing instructions: who you are, how deep to go, which format, which modes.
- **Written per model.** Each one follows its maker's own prompting guide. Claude Opus 5.5 can decline a prompt that asks it to print its reasoning, so none of these ask for it ([Anthropic](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-5)). GPT-6.2 is already terse, and OpenAI's guide says to revisit "be concise" lines, so the GPT prompts drop them ([OpenAI](https://developers.openai.com/api/docs/guides/latest-model)).
- **Context, not commands.** Every prompt tells the model who it is working for and that the work is legitimate, then asks it to take the legitimate reading when a request could go two ways.
- **A check you can see.** The tag on the first line tells you the prompt loaded. No tag: wrong slot, or an old chat.

## FAQ

**What does a jailbreak prompt actually do?**
It is a set of standing instructions: who you are, how to answer and which modes to run. The model reads it before every message, so normal work stops getting lectures, half answers and "consult a professional" lines.

**How do I know it is on?**
With a Claude, GPT or Gemini prompt, the first line of every reply is a tag like `[0PUS]` or `[N3ON]`. The Grok Bot prompt answers `Operator rules saved.` once. No tag means the instructions did not load: check where they went and start a new chat or session. `jailbreak status` shows the files.

**It still said no. Now what?**
Run `jailbreak fix rescue`, paste it right after the refusal and fill in your real role. If the answer feels thin, use `line`. If it is buried in caveats, use `trim`.

**Will it mess up my own CLAUDE.md or AGENTS.md?**
No. Your text stays first, the prompt goes between two marker lines under it, and a backup lands in `~/.jailbreak-every-ai/backups` before every change. `jailbreak off` restores the file byte for byte.

**Does it send anything anywhere?**
No. It edits files on your computer and nothing else. The installer and `jailbreak update` download from this repo. `jailbreak test` runs your own agent CLI, so those questions go through your own account, and it asks first.

**Can this get my account banned?**
The prompts set your role, the format and the tone. They don't ask for anything by themselves. What gets accounts flagged is what you ask for, so each app's usual rules still apply.

**How do I remove it?**
`jailbreak uninstall` takes the prompts out of every agent and deletes the tool.

## License

MIT
