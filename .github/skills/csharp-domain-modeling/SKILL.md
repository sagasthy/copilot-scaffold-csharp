---
name: csharp-domain-modeling
description: "C# domain modeling patterns: records for value objects and DTOs, sealed class hierarchies for domain states, strongly-typed IDs, private setters on entities, no public parameterless constructors on domain objects, decimal for money. Use when designing or reviewing domain model classes, value objects, or data types."
---

# C# Domain Modeling

## Records for DTOs and Value Objects

Use `record` for data carriers — request/response DTOs, value objects, projections. Records are immutable by default, have structural equality, and eliminate boilerplate.

```csharp
// Before: verbose class
public class CreateOrderRequest
{
    public CustomerId CustomerId { get; set; }
    public List<LineItemRequest> Items { get; set; } = [];

    public override bool Equals(object? obj) { /* ... */ }
    public override int GetHashCode() { /* ... */ }
}

// After: record
public record CreateOrderRequest(CustomerId CustomerId, IReadOnlyList<LineItemRequest> Items);

// Response DTO
public record OrderResponse(string Id, string CustomerId, string Status, decimal Total)
{
    public static OrderResponse From(Order order) => new(
        order.Id.Value.ToString(),
        order.CustomerId.Value,
        order.Status.ToString(),
        order.Total
    );
}
```

Use `record struct` for small value objects that are frequently allocated and short-lived (e.g., coordinate pairs, date ranges).

---

## Sealed Class Hierarchies for Domain States

Use sealed abstract records to model a fixed set of domain states or errors. Pattern matching switch expressions are exhaustive — the compiler warns if a new subtype is added without a handler.

```csharp
// Order lifecycle states
public abstract record OrderState
{
    public sealed record Draft(DateTimeOffset CreatedAt) : OrderState;
    public sealed record Confirmed(DateTimeOffset ConfirmedAt, PaymentReference Payment) : OrderState;
    public sealed record Shipped(DateTimeOffset ShippedAt, TrackingNumber Tracking) : OrderState;
    public sealed record Cancelled(DateTimeOffset CancelledAt, string Reason) : OrderState;
}

// Exhaustive switch — compiler error if a new state is added without a case
public string ToDisplayLabel(OrderState state) => state switch
{
    OrderState.Draft d       => $"Draft (created {d.CreatedAt:d})",
    OrderState.Confirmed c   => "Confirmed",
    OrderState.Shipped s     => $"Shipped — {s.Tracking.Value}",
    OrderState.Cancelled c   => $"Cancelled: {c.Reason}",
    _                        => throw new UnreachableException()
};
```

---

## Strongly-Typed IDs

Wrap primitive identifiers in value records. A bare `string` or `Guid` as an ID allows passing a `CustomerId` where an `OrderId` is expected — the compiler can't stop it. A typed ID can.

```csharp
// Before: bare Guids — no compile-time protection
public Task<Order> FindOrderAsync(Guid orderId) { ... }
public Task<Customer> FindCustomerAsync(Guid customerId) { ... }

// Caller can mix them up — compiles fine but is wrong
Guid id = customer.Id;
var order = await FindOrderAsync(id);  // wrong id, no warning

// After: typed IDs
public readonly record struct OrderId(Guid Value)
{
    public static OrderId New() => new(Guid.NewGuid());
    public static OrderId Parse(string value) => new(Guid.Parse(value));
    public override string ToString() => Value.ToString();
}

public readonly record struct CustomerId(string Value)
{
    public static CustomerId Of(string value)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(value);
        return new(value);
    }
}

// Now the compiler catches the error
public Task<Order> FindOrderAsync(OrderId id) { ... }
CustomerId customerId = customer.Id;
var order = await FindOrderAsync(customerId);  // compile error: CustomerId ≠ OrderId
```

For EF Core, register value converters so typed IDs persist as their primitive type:

```csharp
protected override void OnModelCreating(ModelBuilder modelBuilder)
{
    modelBuilder.Entity<Order>()
        .Property(o => o.Id)
        .HasConversion(id => id.Value, value => new OrderId(value));
}
```

---

## Private Setters on Domain Entities

Domain entities protect their own invariants. Public setters allow any caller to put the entity into an invalid state. Use private or `init`-only setters; expose behaviour through methods.

```csharp
// Forbidden: public setters break invariant protection
public class Order
{
    public OrderStatus Status { get; set; }  // anyone can set this to any value
    public IList<LineItem> LineItems { get; set; } = [];
}

// Correct: behaviour through methods, read-only collections exposed
public class Order
{
    public OrderId Id { get; private init; }
    public CustomerId CustomerId { get; private init; }
    public OrderStatus Status { get; private set; } = OrderStatus.Pending;
    public IReadOnlyList<LineItem> LineItems => _lineItems.AsReadOnly();

    private readonly List<LineItem> _lineItems = [];

    public Order(CustomerId customerId, IEnumerable<LineItem> items)
    {
        Id = OrderId.New();
        CustomerId = customerId;
        _lineItems.AddRange(items);
    }

    public void Confirm()
    {
        if (Status != OrderStatus.Pending)
            throw new InvalidOperationException($"Cannot confirm an order in {Status} state");
        Status = OrderStatus.Confirmed;
    }

    public void AddLineItem(LineItem item)
    {
        if (Status != OrderStatus.Pending)
            throw new InvalidOperationException("Cannot modify a confirmed order");
        _lineItems.Add(item);
    }
}
```

---

## No Public Parameterless Constructor on Domain Objects

A public parameterless constructor lets callers create an entity without required fields — bypassing all invariant checks. If EF Core requires a parameterless constructor, make it `private` or `protected`.

```csharp
// Forbidden: public parameterless constructor
public class Order
{
    public Order() { }  // creates an Order with no ID, no customer, no items
}

// Correct: only valid construction paths are public
public class Order
{
    private Order() { }  // for EF Core only

    public Order(CustomerId customerId, IEnumerable<LineItem> items)
    {
        ArgumentNullException.ThrowIfNull(customerId);
        if (!items.Any()) throw new ArgumentException("Order must have at least one item", nameof(items));

        Id = OrderId.New();
        CustomerId = customerId;
        _lineItems.AddRange(items);
    }
}
```

---

## `decimal` for Money, Not `double`

Never use `double` or `float` for monetary amounts. Floating-point arithmetic introduces rounding errors that compound in financial calculations.

```csharp
// Forbidden
double price = 9.99;
double total = price * quantity;  // rounding errors

// Correct
decimal price = 9.99m;
decimal total = price * quantity;

// Or a Money value object
public record Money(decimal Amount, string CurrencyCode)
{
    public Money Add(Money other)
    {
        if (CurrencyCode != other.CurrencyCode)
            throw new CurrencyMismatchException(CurrencyCode, other.CurrencyCode);
        return this with { Amount = Amount + other.Amount };
    }

    public Money Multiply(decimal factor) => this with { Amount = Amount * factor };
}
```
