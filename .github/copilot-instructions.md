# C# Enterprise Quality Standard

These rules apply to every file in this repository. They represent the team's non-negotiable quality floor for AI-assisted code generation.

---

## Quality Standard

**Composition over cleverness.** Fewer moving parts, each composing cleanly, outperform clever one-liners. If you cannot explain what a method does in one sentence, it does too much.

**Root cause over symptom patch.** Before writing a fix, identify why the problem exists. A null check answers "what do I do when this is null?" — the better question is "why is this null?" Compensatory fixes accumulate into unmaintainable code.

**Evidence over intuition.** "I think this might work" is not a reason to generate code. If the type system, test failures, or the existing codebase structure shows something, that is evidence. Guessing is not.

---

## Forbidden Patterns

These patterns must not appear in generated code:

```csharp
// Empty catch — swallows failures silently
catch (Exception) { }
catch (Exception ex) { Console.WriteLine(ex.Message); }

// .Result or .Wait() in async context — causes deadlocks in ASP.NET Core
var order = GetOrderAsync(id).Result;      // forbidden
GetOrderAsync(id).Wait();                  // forbidden

// Throwing for control flow — expected domain failures are not exceptions
throw new Exception("Order not found");    // forbidden; use Result<T> or typed exceptions

// Business logic in controllers
[HttpPost]
public async Task<IActionResult> CreateOrder([FromBody] CreateOrderRequest request)
{
    if (request.Items.Count == 0) { /* validation logic */ }   // forbidden; belongs in service
    var discount = CalculateDiscount(request.CustomerId);      // forbidden; belongs in service
}

// Public setters on domain entities — breaks invariant protection
public class Order
{
    public OrderStatus Status { get; set; }   // forbidden; use private set or init
}
```

---

## Layering Rules

```
Controller/Endpoint → Service → Repository → Database
```

- **Controllers/Endpoints:** HTTP mapping only. No business logic. No `DbContext` access.
- **Services:** Business logic lives here. Transaction scope belongs here.
- **Repositories:** Data access only. Return domain types, not `IQueryable<T>` (leaks EF concerns).
- **Domain types never leave the service layer.** Return DTOs or response records to callers.

```csharp
// Correct: service owns logic, controller maps HTTP
app.MapPost("/orders", async (CreateOrderRequest request, IOrderService orderService) =>
{
    var result = await orderService.CreateOrderAsync(request);
    return result.Match(
        order => Results.Created($"/orders/{order.Id}", OrderResponse.From(order)),
        error => Results.BadRequest(new ErrorResponse(error))
    );
});

// Wrong: business logic and DB access in the endpoint handler
app.MapPost("/orders", async (CreateOrderRequest request, AppDbContext db) =>
{
    var customer = await db.Customers.FindAsync(request.CustomerId);  // DB in endpoint — forbidden
    if (customer == null) return Results.NotFound();                  // domain logic in endpoint
    var order = new Order { CustomerId = request.CustomerId };        // entity construction in endpoint
    db.Orders.Add(order);
    await db.SaveChangesAsync();
    return Results.Created($"/orders/{order.Id}", order);             // entity leaked to HTTP layer
});
```

---

## Async Rules

Always `await` Tasks. Never use `.Result`, `.Wait()`, or `GetAwaiter().GetResult()` in application code.

```csharp
// Forbidden — deadlocks under ASP.NET Core's synchronisation context
var order = orderService.GetOrderAsync(id).Result;

// Correct
var order = await orderService.GetOrderAsync(id);
```

Mark methods `async` all the way up the call chain. Do not mix sync and async at any layer.

---

## Exception Mapping

Exception-to-HTTP translation belongs in middleware or a minimal API `Results.Problem` response, not in service methods. Services return `Result<T>` or throw typed domain exceptions; the boundary layer maps to status codes.

```csharp
// Global exception handler middleware — owns the mapping
app.UseExceptionHandler(exceptionApp =>
{
    exceptionApp.Run(async context =>
    {
        var feature = context.Features.Get<IExceptionHandlerFeature>();
        var response = feature?.Error switch
        {
            OrderNotFoundException ex => (404, new ErrorResponse("ORDER_NOT_FOUND", ex.Message)),
            OrderValidationException ex => (400, new ErrorResponse("VALIDATION_ERROR", ex.Message)),
            _ => (500, new ErrorResponse("INTERNAL_ERROR", "An unexpected error occurred"))
        };
        context.Response.StatusCode = response.Item1;
        await context.Response.WriteAsJsonAsync(response.Item2);
    });
});
```

---

## Code Review Standard

When reviewing code, name the problem before proposing a fix. A suggestion of the form "change X to Y" without explaining why X is wrong lowers the team's understanding.

If a suggestion solves the immediate problem but introduces a new one (a null check that hides a design flaw, a `.Result` that works but deadlocks under load), flag the tradeoff. Do not silently lower the quality bar to make the code pass a check.
