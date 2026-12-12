---
name: design-ui
description: Design and build the user interface part of a ticket from a UI kit's own docs and components, never from memory - the plan names each screen and component, the builder copies the kit's examples, and the factory lints the result. Use when the agent-factory prompt says a UI kit is at .factory/ui-kit and the ticket adds or changes what a user sees. Changes no back-end behaviour.
---

# design-ui

An add-on to `fix-defect`, `add-feature` and `refine-code`. Those skills say
what to do with a ticket; this one says how to do its **user-facing** part.
The UI kit is a design system: its docs, in `.factory/ui-kit/`, are the only
source of truth for how a screen looks and which components exist.

A ticket often has a back-end half and a UI half. Do the back end as the main
skill says. Apply this skill only to what a user sees: a screen, a component,
a form, a message in the interface. A ticket that changes no user-facing code
ignores this skill.

## When to Use

- The prompt says a UI kit is at `.factory/ui-kit` and the ticket adds or
  changes anything a user sees.

## How It Works

### Ground rules (smaller models break these most)

1. **Only what the kit documents.** A component, prop, variant or icon exists
   only if you saw it in the kit's docs in this session. Never use one from
   memory, and never invent one.
2. **Copy, then adapt.** Start from the example in the component's own doc
   and change only the text, data and handlers.
3. **Props come from the props table.** If a prop is not in the component's
   table, it does not exist.
4. **No hand-made look.** Do not write your own CSS colours, sizes, fonts or
   styles for what a kit component already covers, and do not add another UI
   or icon library. Layout goes in the wrappers and layout props the kit's
   rules name.
5. **Missing component?** Use the closest kit component. If none fits, write
   a `Ruling:` line in `evidence.md` saying what was missing; do not build
   your own.
6. **Never copy the kit's source** into the repo, and never edit anything
   under `node_modules`.

### Plan phase (only if the ticket changes a screen)

Read, in this order: `.factory/ui-kit/agents/global.md`,
`.factory/ui-kit/agents/rules.md`, then `.factory/ui-kit/agents/components/index.md`.
Add this to `.factory/plan.md`, before `### Test cases`:

```markdown
### UI
- Screen: <name>, in <file path>. <what the user does there, one sentence>
  - Components: <Name> (agents/components/<file>.md), ... only names from index.md
  - Overlay: <none | Dialog | Sheet | AlertDialog>, and why, by the kit's dialog-or-drawer rule
  - States: loading <how>, empty <how>, error <how>
  - Text: <the exact labels, headings and messages the user sees>
```

Add test cases for each screen state (the normal view, empty, error) and
for each action (what the user clicks and what then shows).

### Code phase

1. Read `global.md` and `rules.md` again, then open the doc of every
   component the plan lists. Read the doc before you write the line that
   uses it.
2. If the repo has no app yet and the plan says to create one: read
   `.factory/ui-kit/agents/setup.md` and `.factory/ui-kit/README.md`, install
   the package named in `.factory/ui-kit/package.json` (and its peer
   dependencies, which the plan must name), import its style files once at the
   app's entry point, and wrap the root in the kit's provider. Do exactly
   that, nothing else.
3. Build each screen from the plan's UI section, with the plan's text word
   for word. Every state in the plan must be reachable.
4. Run the repo's type check, build and tests for what you changed.
5. The factory lints your `.jsx` and `.tsx` files with the kit's own rules
   and sends any error back to you as a blocking finding. A rule you broke
   is named in the finding: open `rules.md`, fix the code, never silence the
   rule.

### Review phase

The `ux-reviewer` agent checks the diff against the kit's `rules.md` and the
plan's UI section.

## Hard Rules

- Never pass `className`, `style`, `asChild` or `render` to a kit component,
  and never set the kit's CSS variables.
- Never write a raw colour value (hex, `rgb()`) in a component.
- Never disable or skip a lint rule, and never delete a test to get green.
- Do not change files outside the plan's list.

## Examples

**Fits:** "Add a settings page where a user can turn email alerts on and
off." The plan's UI section lists a page, a switch with its label, a save
button, and the loading and error states, each from the kit's docs.

**Does not apply:** "Return 429 when a user resends a code more than 5 times
an hour." No screen changes; use the main skill only.
