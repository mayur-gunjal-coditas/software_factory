# Start here: agent-factory in plain words

Written for anyone, including people who do not write code.

## What is it?

You write down a job, for example "the login button does nothing" or "add a
search box". An AI assistant does the work: it plans, changes the code, tests
the change, and checks its own work. Then it shows you the result as a
**proposal**. Nothing is added to your project until you say yes.

You are always the boss. The factory never adds anything on its own.

## Words you will see

| Word | What it means |
|---|---|
| **Repo** | Your project's folder, where all its code lives |
| **Ticket** | A written request for one job ("fix this", "add that") |
| **Agent** | The AI assistant that does the work |
| **Plan** | What the agent says it will do, shown before it starts |
| **PR (pull request)** | The finished work, shown as a proposal for you to read. Saying yes is called **merging** |
| **Console** | The web page on your own computer where you run and watch everything |

## What you need (once per computer)

1. **Git** and **Node.js** (version 18 or newer), installed.
2. On Windows, **Git Bash** (it comes with Git).
3. A way for the AI to log in. Either an AI account you already use, or an
   **API key** (a long password for an AI service).

Then, in Git Bash, run these two lines one time:

```bash
git clone https://github.com/mayur-gunjal-coditas/software_factory ~/.agent-factory/kit
echo 'export PATH="$HOME/.agent-factory/kit/bin:$PATH"' >> ~/.bashrc
```

Close Git Bash and open it again.

## Using it: 4 steps

**1. Open Git Bash inside your project folder.**
In File Explorer, open your project folder, right-click an empty space and
choose **Open Git Bash here**.

**2. Type this and press Enter:**

```bash
factory ui
```

A web page opens at `http://localhost:8090/`. Only your computer can see it.
Keep the Git Bash window open while you work. Press Ctrl+C in it to stop.

**3. Ask for a job.**
Click **New request**. Type what you want in plain words, or pick one of your
open tickets, then click **Run the factory**.

**4. Read the plan, then decide.**
The agent shows its plan first. You choose:

| Button | What happens |
|---|---|
| **Approve and build** | The agent starts working |
| **Send answers** | The agent had questions. Answer them and it rewrites the plan |
| **Reject** | Nothing is built |

When it finishes, you get a pull request. Read it. If you are happy, click
**Merge into main**. If not, close it. Nothing has changed in your project
until you merge.

## While it works

The run page shows five steps: **Planner, Builder, Reviewers, Tests, Pull
request**. You can also:

- **Change the ticket** while it runs, if you change your mind.
- **Stop** the run at any time.
- **Retry from here** if a step fails. Earlier work is kept.

## Is it safe?

- It never adds work to your project without your click.
- It works on a temporary copy, so your own files are not touched.
- Passwords and keys are hidden (shown as `***`) in everything it saves.
- It runs on your computer as you. Only give it jobs that you or your team
  wrote, never text from strangers.

## If something goes wrong

| What you see | What to do |
|---|---|
| `factory` is not found | Close Git Bash and open it again. If it still fails, repeat the two setup lines |
| "not a git repository" | You opened Git Bash in the wrong folder. Open it inside your project |
| "not signed in" or "key rejected" | The AI login is missing or wrong. In the console, open **Settings** and fix the key |
| The run stops and hands the ticket back | The ticket was too vague or too big. Read the message on the run page, add details, and run again |
| It is slow | Normal. A run takes a few minutes, longer on busy or shared AI servers |

## Want more?

The full guide for developers, with GitHub setup, labels and every option,
is [GUIDE.md](GUIDE.md).
