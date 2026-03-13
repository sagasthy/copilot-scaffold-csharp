---
name: csharp-error-handling
description: "C# error handling patterns: Result<T> for expected failures, sealed domain error hierarchies, no exceptions for control flow, typed domain exceptions, global exception middleware. Use when writing or reviewing error handling, exception types, or failure modelling in C# code."
---

# C# Error Handling

## Result Types for Expected Failures

Expected domain failures (not found, validation errors, business rule violations) are not exceptional — they are part of normal program flow. Do not throw exceptions for them. Use a `Result<T>` type so the caller is forced to handle both outcomes.

```csharp
// Before: exception used for control flow
public async Task<Order> CreateOrderAsync(CreateOrderRequest request)
{
    var customer = await _customerRepo.FindAsync(request.CustomerId);
    if (customer is null)
        throw new Exception("Customer not found");  // forces caller to catch

    if (request.Items.Count == 0)
        throw new Exception("Order must have items");

    return await _orderRepo.CreateAsync(new Order(customer.Id, request.Items));
}

// After: Result type — outcome is in the return type
public async Task<Result<Order, OrderError>> CreateOrderAsync(CreateOrderRequest request)
{
    var customer = await _customerRepo.FindAsync(request.CustomerId);
    if (customer is null)
        return Result.Failure<Order, OrderError>(new OrderError.CustomerNotFound(request.CustomerId));

    if (request.Items.Count == 0)
        return Result.Failure<Order, OrderError>(new OrderError.EmptyItems());

    var order = await _orderRepo.CreateAsync(new Order(customer.Id, request.Items));
    return Result.Success<Order, OrderError>(order);
}
```

Using a library like [ErrorOr](https://github.com/amantinband/error-or) or [FluentResults](https://github.com/altmann/FluentResults) is fine. The key is that failure is represented in the type, not the exception mechanism.

---

## Sealed Domain Error Hierarchies

Define domain errors as sealed class hierarchies. The compiler enforces exhaustive handling in switch expressions.

```csharp
public abstract record OrderError
{
    public sealed record CustomerNotFound(string CustomerId) : OrderError;
    public sealed record EmptyItems() : OrderError;
    public sealed record InsufficientInventory(string Sku, int Requested, int Available) : OrderError;
}

// Exhaustive switch — compiler warns if a new subtype is added without a case
public IResult ToHttpResult(OrderError error) => error switch
{
    OrderError.CustomerNotFound e    => Results.NotFound(new ErrorResponse("CUSTOMER_NOT_FOUND", e.CustomerId)),
    OrderError.EmptyItems            => Results.BadRequest(new ErrorResponse("EMPTY_ITEMS", "Order must have items")),
    OrderError.InsufficientInventory e => Results.UnprocessableEntity(
        new ErrorResponse("INSUFFICIENT_INVENTORY", $"{e.Sku}: requested {e.Requested}, available {e.Available}")),
    _                                => Results.Problem()
};
```

---

## Typed Exceptions for Unexpected Failures

When a failure is genuinely unexpected (infrastructure error, programming error), throw a typed exception — not `Exception` or `ApplicationException`.

```csharp
// Forbidden
throw new Exception("Database connection failed");
throw new ApplicationException("Unexpected state in payment processor");

// Correct: typed exceptions with context
public sealed class OrderPersistenceException : Exception
{
    public OrderId OrderId { get; }

    public OrderPersistenceException(OrderId orderId, string message, Exception inner)
        : base(message, inner)
    {
        OrderId = orderId;
    }
}

// Usage
try
{
    await _dbContext.SaveChangesAsync();
}
catch (DbUpdateException ex)
{
    throw new OrderPersistenceException(order.Id, "Failed to persist order", ex);
}
```

---

## No Exception Swallowing

Every catch block must either rethrow, wrap and rethrow with context, or handle and log with full detail. An empty catch block or one that only logs is forbidden.

```csharp
// Forbidden: silent swallow
try { await ProcessAsync(order); }
catch (Exception) { }

// Forbidden: log only, execution continues in unknown state
try { await ProcessAsync(order); }
catch (Exception ex) { _logger.LogError(ex.Message); }

// Correct: wrap with context and rethrow
try { await ProcessAsync(order); }
catch (PaymentGatewayException ex)
{
    throw new OrderProcessingException(order.Id, "Payment processing failed", ex);
}

// Correct: handle gracefully with full context
try { await SendConfirmationEmailAsync(order); }
catch (EmailDeliveryException ex)
{
    _logger.LogWarning(ex, "Confirmation email failed for order {OrderId}; queuing for retry", order.Id);
    await _retryQueue.EnqueueAsync(new ConfirmationEmailJob(order.Id));
}
```

---

## Nullable Reference Types

Enable nullable reference types (`<Nullable>enable</Nullable>` in `.csproj`). Treat every compiler warning as an error for null safety.

```csharp
// With nullable enabled, this is a compile warning — the type says it can be null
Customer? customer = await _repo.FindAsync(id);
ProcessOrder(customer);  // warning: customer may be null

// Correct: handle null explicitly
Customer? customer = await _repo.FindAsync(id);
if (customer is null)
    return Result.Failure<Order, OrderError>(new OrderError.CustomerNotFound(id));

ProcessOrder(customer);  // customer is non-null here — compiler knows
```

Never use the null-forgiving operator (`!`) to silence warnings without a comment explaining why the value is guaranteed non-null at that point.

```csharp
// Forbidden without justification
var name = customer!.Name;

// Acceptable with explanation
// customer is non-null here: we just created it two lines above and this is synchronous
var name = customer!.Name;
```
