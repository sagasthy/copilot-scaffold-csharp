#!/bin/bash
# post-edit.sh
#
# Runs after Copilot edits a file. Surfaces common C# code smells as suggestions.
# These are non-blocking — the developer sees the message and decides what to do.
#
# Input (stdin): JSON with { "filePath": "...", "fileContent": "..." }
# Output (stdout): JSON with { "messages": [{ "line": N, "message": "..." }, ...] }

set -euo pipefail

input=$(cat)
filePath=$(echo "$input" | jq -r ".filePath // empty")

# Only process C# files
if [[ ! "$filePath" =~ \.cs$ ]]; then
  echo '{"messages": []}'
  exit 0
fi

fileContent=$(echo "$input" | jq -r ".fileContent // empty")
if [[ -z "$fileContent" && -f "$filePath" ]]; then
  fileContent=$(cat "$filePath")
fi

if [[ -z "$fileContent" ]]; then
  echo '{"messages": []}'
  exit 0
fi

messages='[]'

add_message() {
  local line=$1
  local text=$2
  messages=$(echo "$messages" | jq --argjson ln "$line" --arg msg "$text" \
    '. += [{"line": $ln, "message": $msg}]')
}

lineNum=0
while IFS= read -r line; do
  lineNum=$((lineNum + 1))

  # .Result or .Wait() — potential deadlock in ASP.NET Core
  if echo "$line" | grep -qE '\.(Result|Wait[[:space:]]*\()'; then
    add_message "$lineNum" \
      "[post-edit suggestion] .Result and .Wait() block the calling thread and can deadlock under ASP.NET Core's synchronisation context. Use 'await' instead."
  fi

  # catch (Exception) — too broad
  if echo "$line" | grep -qE 'catch[[:space:]]*\([[:space:]]*(Exception|System\.Exception)[[:space:]]*(e|ex|exception|_)?[[:space:]]*\)'; then
    add_message "$lineNum" \
      "[post-edit suggestion] Catching Exception is too broad — it swallows unexpected failures alongside expected ones. Catch the most specific type that represents the failure you expect here."
  fi

  # new Exception() or new ApplicationException() — suggest typed exceptions
  if echo "$line" | grep -qE 'new[[:space:]]+(Exception|ApplicationException|SystemException)[[:space:]]*\('; then
    add_message "$lineNum" \
      "[post-edit suggestion] Avoid throwing Exception or ApplicationException directly. Define a typed domain exception (e.g., class OrderNotFoundException : Exception) so callers can catch and handle specific failure cases."
  fi

  # foreach where LINQ would be clearer
  if echo "$line" | grep -qE 'foreach[[:space:]]*\([[:space:]]*var[[:space:]]+[[:alnum:]_]+[[:space:]]+in[[:space:]]+[[:alnum:]_]'; then
    add_message "$lineNum" \
      "[post-edit suggestion] Consider whether this foreach loop can be expressed as a LINQ pipeline (.Where(...).Select(...).ToList()). LINQ expresses intent more clearly than imperative loops."
  fi

  # Public auto-property with get/set — may expose mutable state on domain objects
  if echo "$line" | grep -qE 'public[[:space:]]+[^(]+[[:space:]]*\{[[:space:]]*get;[[:space:]]*set;[[:space:]]*\}'; then
    add_message "$lineNum" \
      "[post-edit suggestion] Public setters allow any caller to put this object into an invalid state. If this is a domain entity or value object, consider private set, init, or exposing state changes through methods that enforce invariants."
  fi

  # string used as an ID parameter
  if echo "$line" | grep -qiE '[([:space:]]string[[:space:]]+(customerId|orderId|productId|userId|tenantId)([[:space:],)]|$)'; then
    add_message "$lineNum" \
      "[post-edit suggestion] Using string as an identifier type allows callers to pass any string where a specific ID is expected. Consider a strongly-typed ID record (e.g., readonly record struct OrderId(string Value)) to prevent mix-ups at compile time."
  fi

  # IQueryable<T> — leaks EF Core concerns
  if echo "$line" | grep -qE 'IQueryable[[:space:]]*<'; then
    add_message "$lineNum" \
      "[post-edit suggestion] Returning IQueryable<T> leaks EF Core query-composition concerns to the caller and prevents materialisation control. Return IReadOnlyList<T> or IEnumerable<T> instead, and materialise with .ToListAsync() inside the repository."
  fi

  # Console.WriteLine — suggest ILogger
  if echo "$line" | grep -qE 'Console\.(WriteLine|Write|Error\.WriteLine|Error\.Write)[[:space:]]*\('; then
    add_message "$lineNum" \
      "[post-edit suggestion] Use ILogger<T> instead of Console.WriteLine. Loggers support levels, structured output, and production configuration. Inject ILogger<YourClass> via the constructor."
  fi

done <<< "$fileContent"

echo "{\"messages\": $messages}"
