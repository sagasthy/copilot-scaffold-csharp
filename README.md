# GitHub Copilot C# Enterprise Scaffold

A ready-to-use Copilot configuration for C# teams — covering legacy codebases (WebForms, ASP.NET MVC 4/5, WCF, ADO.NET) and modern ASP.NET Core (C# 10+). Copy `.github/` into your repo and Copilot becomes aware of your team's quality standards, architectural rules, and migration strategy.

---

## Installation

```bash
cp -r .github/ /path/to/your-csharp-repo/.github/
```

Commit the `.github/` directory. Copilot will pick up the files automatically in VS Code.

For agents, ensure your team has GitHub Copilot Chat enabled in VS Code (extension: `GitHub.copilot-chat`).

---

## What's Included

| Path | Purpose |
|------|---------|
| `.github/copilot-instructions.md` | Repo-wide quality standard — always active |
| `.github/skills/csharp-error-handling/` | Result types, no exception flow control, specific exception types |
| `.github/skills/csharp-linq/` | LINQ over imperative loops, deferred execution, async queries |
| `.github/skills/csharp-testing/` | xUnit + Moq + FluentAssertions + WebApplicationFactory |
| `.github/skills/csharp-domain-modeling/` | Records, sealed hierarchies, strongly-typed IDs, value objects |
| `.github/skills/aspnetcore-architecture/` | Layering, DI, EF Core, minimal APIs vs controllers |
| `.github/skills/legacy-modernization/` | Strangler fig, anti-corruption, WebForms/WCF → Core migration |
| `.github/agents/aspnetcore-expert.agent.md` | Architecture guidance for ASP.NET Core |
| `.github/agents/legacy-modernizer.agent.md` | Safe WebForms/MVC5/WCF → Core migration |
| `.github/agents/test-writer.agent.md` | xUnit, Moq, Testcontainers, WebApplicationFactory |
| `.github/hooks/pre-command.sh` | Block dangerous shell and SQL operations |
| `.github/hooks/post-edit.sh` | Code smell suggestions after C# edits |

---

## Two Layers of Knowledge

### Always-on: `.github/copilot-instructions.md`

Injected into every Copilot suggestion, regardless of what file is open or what task is underway. Keep this to non-negotiable rules: the quality standard, forbidden patterns, and layering laws. The shorter it is, the more it actually influences behaviour.

### On-demand: `.github/skills/`

Skills are loaded by Copilot when they're relevant to the current task — not on every file open. Each skill has a `SKILL.md` with a `description` field that tells Copilot when to use it. The description is the routing key: it should say both what the skill covers and the conditions under which it applies.

```
.github/skills/
└── csharp-error-handling/
    └── SKILL.md          ← frontmatter: name + description
                           ← body: the actual patterns and examples
```

A skill about LINQ costs zero context when you're writing a domain model. With always-on instruction files, you pay for everything all the time.

**Write the description carefully.** "Use when writing or reviewing error handling, Result types, or exception handling in C# code" loads the skill at the right moment. "C# patterns" loads it for everything.

**Show, don't describe.** Every principle should have a before/after code block. Copilot reasons in code. Abstract principles without examples are ignored.

---

## Agents

Agents are purpose-built assistants you invoke with `@agent-name` in Copilot Chat.

### `@aspnetcore-expert`
Use when designing or reviewing ASP.NET Core code: service layer, EF Core, minimal APIs or controllers, DI, middleware. Ask it to review a class for architectural violations or to generate new code following your team's conventions.

```
@aspnetcore-expert review this service class for layering violations
@aspnetcore-expert generate a minimal API endpoint for creating an order
```

### `@legacy-modernizer`
Use when touching legacy WebForms, MVC 5, or WCF code, or when planning a migration. It will assess risk, identify seams, and propose incremental steps rather than rewrites.

```
@legacy-modernizer how do I extract this WebForms code-behind into a service?
@legacy-modernizer what's the safest way to replace this WCF service with ASP.NET Core?
```

### `@test-writer`
Use when you need tests for existing code, or want to validate test quality. It writes behavior-focused tests, not implementation tests — your tests survive refactors.

```
@test-writer write unit tests for OrderService.CreateOrderAsync
@test-writer add an integration test for the POST /orders endpoint using WebApplicationFactory
```

---

## Hook System

### `pre-command.sh`
Runs before Copilot executes a terminal command. Blocks destructive operations:
- Force push without `--force-with-lease`
- `rm -rf` on root paths
- `DROP TABLE` / `DROP DATABASE`
- `DELETE FROM` without a `WHERE` clause
- `chmod 777`
- `TRUNCATE TABLE`
- `dotnet ef database drop` without `--force`

Adapt the patterns in `pre-command.sh` to match your team's guardrails. The companion `pre-command.json` registers the hook with Copilot.

### `post-edit.sh`
Runs after Copilot edits a `.cs` file. Surfaces common code smells:
- `.Result` or `.Wait()` on a Task — potential deadlock
- `catch (Exception` — too broad, catch specific types
- `new Exception(` or `new ApplicationException(` — define typed domain exceptions
- `foreach` over collections where LINQ would be clearer
- Public setters on domain entities — use private setters or `init`
- `string` used as an identifier type — use a strongly-typed ID record
- `IQueryable<T>` leaking out of repositories
- `Console.WriteLine` — use `ILogger<T>` instead

These are suggestions, not blocks. The developer sees the message and decides. The companion `post-edit.json` registers the hook with Copilot.

---

## Runbooks

### Debug Runbook (4-Session Protocol)

When a bug is hard to pin down, open four Copilot Chat sessions in parallel — one per hypothesis — rather than exploring sequentially. Each session gets a single focused question. Compare conclusions before acting.

Example for a `NullReferenceException` in order processing:

| Session | Hypothesis |
|---------|-----------|
| 1 | `order.Customer` is null — trace where `Customer` is loaded |
| 2 | EF Core lazy loading — navigation property accessed outside `DbContext` scope |
| 3 | Missing `await` — async method returning a `Task<T>` synchronously accessed via `.Result` |
| 4 | Recent commit introduced the regression — `git log --oneline -20 -- OrderService.cs` |

All four run at the same time. You converge on the answer faster than one long conversation that goes down wrong paths.

---

### Code Review Runbook

Before asking Copilot to fix code in a review:

1. **Name the problem first.** Ask `@aspnetcore-expert what's wrong with this code?` before asking it to fix anything. You need to understand the issue, not just apply the patch.
2. **Verify the fix composes.** If the suggested fix adds a null check, ask why the value is null. Compensatory fixes (patching the symptom) accumulate into unmaintainable code.
3. **Check the boundary.** Every service method should be reviewable for: what comes in (input type), what goes out (return type or exception), and what it depends on (injected services). If any of these are unclear, that's the review feedback.

---

## Extending the Scaffold

**Adding a skill:**
1. Create `.github/skills/<topic>/SKILL.md`
2. Set `name` to match the directory name
3. Write a `description` that says what it covers *and when to use it* — this is how Copilot decides to load it
4. Add before/after examples — minimum two per principle
5. Add a row to the table above

**Adding an agent:**
1. Create `.github/agents/<name>.agent.md`
2. Keep the system prompt under 500 words — specificity beats length
3. Document usage in the Agents section above

**Raising the quality bar:**
Edit `.github/copilot-instructions.md`. This file applies to every suggestion in the repo. Be deliberate — every line costs context budget on every interaction.

---

## References

- [GitHub Copilot documentation](https://docs.github.com/en/copilot)
- [VS Code Copilot extension](https://marketplace.visualstudio.com/items?itemName=GitHub.copilot-chat)
- [Copilot agent skills reference](https://code.visualstudio.com/docs/copilot/customization/agent-skills)
- [Copilot custom instructions reference](https://docs.github.com/en/copilot/customizing-copilot/adding-custom-instructions-for-github-copilot)
