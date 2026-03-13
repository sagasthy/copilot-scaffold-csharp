---
name: csharp-linq
description: "C# LINQ patterns: replacing imperative loops with LINQ queries, deferred vs immediate execution, async enumeration with EF Core, avoiding N+1 queries, grouping and projections. Use when writing or reviewing collection transformation, querying, or data projection code in C#."
---

# C# LINQ Patterns

## LINQ Over Imperative Loops

Replace `foreach` loops that transform or filter collections with LINQ. LINQ expresses intent; loops express mechanics.

```csharp
// Before: imperative, reads as "how"
var activeEmails = new List<string>();
foreach (var customer in customers)
{
    if (customer.IsActive)
        activeEmails.Add(customer.Email);
}

// After: declarative, reads as "what"
var activeEmails = customers
    .Where(c => c.IsActive)
    .Select(c => c.Email)
    .ToList();
```

```csharp
// Before: accumulator loop
decimal totalRevenue = 0;
foreach (var order in orders)
{
    if (order.IsPaid)
        totalRevenue += order.Amount;
}

// After
decimal totalRevenue = orders
    .Where(o => o.IsPaid)
    .Sum(o => o.Amount);
```

---

## Method Syntax Over Query Syntax

Prefer method (fluent) syntax over SQL-style query syntax. Method syntax composes better with async extensions and is consistent with the rest of the codebase.

```csharp
// Query syntax — avoid unless the query has multiple joins and is genuinely clearer
var result = from o in orders
             where o.Status == OrderStatus.Confirmed
             select new OrderSummary(o.Id, o.Total);

// Method syntax — prefer
var result = orders
    .Where(o => o.Status == OrderStatus.Confirmed)
    .Select(o => new OrderSummary(o.Id, o.Total));
```

---

## Deferred vs Immediate Execution

LINQ queries are deferred — they don't execute until enumerated. Call `.ToList()`, `.ToArray()`, or `.ToDictionary()` to materialise when you need a snapshot or will enumerate more than once.

```csharp
// Bug: query executes twice — two round trips to the database (or two iterations)
IEnumerable<Order> query = orders.Where(o => o.IsPaid);
var count = query.Count();      // executes once
var first = query.First();      // executes again

// Correct: materialise once
var paid = orders.Where(o => o.IsPaid).ToList();
var count = paid.Count;
var first = paid[0];
```

When working with EF Core, always materialise before leaving the repository method — never return `IQueryable<T>` from a repository.

```csharp
// Forbidden: leaks EF query composition to the caller
public IQueryable<Order> GetOrders() => _db.Orders.Where(o => o.IsActive);

// Correct: materialise inside the repository
public async Task<IReadOnlyList<Order>> GetActiveOrdersAsync(CancellationToken ct = default)
    => await _db.Orders
        .Where(o => o.IsActive)
        .ToListAsync(ct);
```

---

## Async LINQ With EF Core

Use the async LINQ extensions from `Microsoft.EntityFrameworkCore` when querying a database. Never call sync LINQ terminal operations on an EF Core query — they block the thread pool.

```csharp
// Forbidden: sync terminal operation on an EF Core query
var orders = _db.Orders.Where(o => o.CustomerId == customerId).ToList();  // blocks thread

// Correct: async terminal operation
var orders = await _db.Orders
    .Where(o => o.CustomerId == customerId)
    .ToListAsync(cancellationToken);

// Other async terminals
var count  = await _db.Orders.CountAsync(o => o.IsPaid, ct);
var exists = await _db.Orders.AnyAsync(o => o.Id == id, ct);
var single = await _db.Orders.FirstOrDefaultAsync(o => o.Id == id, ct);
```

---

## Avoid N+1 Queries

Load related data with `.Include()` rather than accessing navigation properties in a loop.

```csharp
// N+1: one query for orders, then one query per order to load line items
var orders = await _db.Orders.ToListAsync(ct);
foreach (var order in orders)
{
    // EF Core triggers a SELECT for each order's LineItems
    var items = order.LineItems;
}

// Correct: single query with explicit Include
var orders = await _db.Orders
    .Include(o => o.LineItems)
    .ToListAsync(ct);
```

Use `.AsSplitQuery()` for large result sets with multiple `Include` chains to avoid a cartesian explosion:

```csharp
var orders = await _db.Orders
    .Include(o => o.LineItems)
    .Include(o => o.Payments)
    .AsSplitQuery()
    .ToListAsync(ct);
```

---

## Projections Over Full Entity Loads

When you only need a subset of fields, project into a DTO instead of loading the full entity. This reduces data transfer and avoids hydrating fields you don't need.

```csharp
// Inefficient: loads all columns, all navigation properties
var orders = await _db.Orders.Include(o => o.Customer).ToListAsync(ct);
var summaries = orders.Select(o => new OrderSummary(o.Id, o.Customer.Name, o.Total));

// Correct: project in the query — only the needed columns hit the wire
var summaries = await _db.Orders
    .Select(o => new OrderSummary(o.Id, o.Customer.Name, o.Total))
    .ToListAsync(ct);
```

---

## Grouping and Lookup

```csharp
// Before: manual dictionary-building loop
var byStatus = new Dictionary<OrderStatus, List<Order>>();
foreach (var order in orders)
{
    if (!byStatus.TryGetValue(order.Status, out var list))
    {
        list = new List<Order>();
        byStatus[order.Status] = list;
    }
    list.Add(order);
}

// After
var byStatus = orders
    .GroupBy(o => o.Status)
    .ToDictionary(g => g.Key, g => g.ToList());

// Or use ToLookup for a read-only multi-value lookup
var lookup = orders.ToLookup(o => o.Status);
var confirmed = lookup[OrderStatus.Confirmed];
```
