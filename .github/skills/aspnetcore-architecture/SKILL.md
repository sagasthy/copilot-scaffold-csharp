---
name: aspnetcore-architecture
description: "ASP.NET Core architecture patterns: constructor DI, service/repository layering, EF Core DbContext scope, minimal APIs vs controllers, DTOs at boundaries, middleware for cross-cutting concerns. Use when designing, writing, or reviewing ASP.NET Core application structure."
---

# ASP.NET Core Architecture

## Constructor Injection Only

Register dependencies in `Program.cs` and inject via constructors. Never use `ServiceLocator`, static access to `IServiceProvider`, or property injection.

```csharp
// Forbidden: service locator — hidden dependency, untestable
public class OrderService
{
    public async Task<Order> CreateOrderAsync(CreateOrderRequest request)
    {
        var repo = ServiceLocator.Current.GetService<IOrderRepository>();  // forbidden
        // ...
    }
}

// Correct: constructor injection
public class OrderService : IOrderService
{
    private readonly IOrderRepository _orderRepo;
    private readonly ICustomerRepository _customerRepo;
    private readonly ILogger<OrderService> _logger;

    public OrderService(
        IOrderRepository orderRepo,
        ICustomerRepository customerRepo,
        ILogger<OrderService> logger)
    {
        _orderRepo = orderRepo;
        _customerRepo = customerRepo;
        _logger = logger;
    }
}
```

Register in `Program.cs`:

```csharp
builder.Services.AddScoped<IOrderService, OrderService>();
builder.Services.AddScoped<IOrderRepository, OrderRepository>();
```

---

## Layering: Endpoint/Controller → Service → Repository

```
HTTP Request → Endpoint/Controller → Service → Repository → Database
              (maps HTTP)           (owns logic) (owns data)
```

**Endpoints/Controllers:** HTTP mapping only. Validate input shape. Call one service method. Map result to HTTP response. No `DbContext`.

**Services:** Business logic. Transaction scope. Orchestrate repositories and domain objects. Return domain types or DTOs — never `IActionResult` or `IResult`.

**Repositories:** Data access only. Return domain types or projections. Never return `IQueryable<T>`.

```csharp
// Correct: minimal API endpoint delegates immediately to service
app.MapPost("/orders", async (
    [FromBody] CreateOrderRequest request,
    IOrderService orderService,
    CancellationToken ct) =>
{
    var result = await orderService.CreateOrderAsync(request, ct);

    return result.Match(
        order  => Results.Created($"/orders/{order.Id}", OrderResponse.From(order)),
        error  => error.ToHttpResult()
    );
})
.WithName("CreateOrder")
.Produces<OrderResponse>(201)
.ProducesProblem(400);

// Correct: service owns logic and transaction
public sealed class OrderService : IOrderService
{
    public async Task<Result<Order, OrderError>> CreateOrderAsync(
        CreateOrderRequest request, CancellationToken ct = default)
    {
        var customer = await _customerRepo.FindAsync(request.CustomerId, ct);
        if (customer is null)
            return new OrderError.CustomerNotFound(request.CustomerId);

        var order = new Order(customer.Id, request.Items);
        await _orderRepo.SaveAsync(order, ct);
        return order;
    }
}
```

---

## DbContext Lifetime

`DbContext` is `Scoped` — one instance per HTTP request. Never inject `DbContext` into a `Singleton` service (causes a captive dependency). Never share `DbContext` across threads.

```csharp
// Forbidden: DbContext injected into singleton
builder.Services.AddSingleton<ICacheService, CacheService>();

public class CacheService : ICacheService
{
    private readonly AppDbContext _db;  // forbidden: DbContext has request lifetime, not singleton
    public CacheService(AppDbContext db) { _db = db; }
}

// Correct: use IDbContextFactory<T> in singletons or background services
builder.Services.AddSingleton<IBackgroundSyncService, BackgroundSyncService>();

public class BackgroundSyncService : IBackgroundSyncService
{
    private readonly IDbContextFactory<AppDbContext> _dbFactory;

    public BackgroundSyncService(IDbContextFactory<AppDbContext> dbFactory)
    {
        _dbFactory = dbFactory;
    }

    public async Task SyncAsync(CancellationToken ct)
    {
        await using var db = await _dbFactory.CreateDbContextAsync(ct);
        // use db only within this scope
    }
}
```

---

## DTOs at Boundaries

EF Core entities must not cross the service boundary into HTTP handlers. Return DTOs or response records. This decouples the API contract from the database schema.

```csharp
// Forbidden: EF Core entity returned from endpoint
app.MapGet("/orders/{id}", async (OrderId id, AppDbContext db) =>
{
    var order = await db.Orders.FindAsync(id);  // entity returned directly
    return order is null ? Results.NotFound() : Results.Ok(order);  // @Entity in HTTP response
});

// Correct: service maps entity to response DTO
app.MapGet("/orders/{id}", async (OrderId id, IOrderService orderService) =>
{
    var result = await orderService.FindAsync(id);
    return result is null ? Results.NotFound() : Results.Ok(result);  // result is OrderResponse
});

// OrderResponse is a pure record — no EF Core attributes, no navigation properties
public record OrderResponse(string Id, string CustomerId, string Status, decimal Total)
{
    public static OrderResponse From(Order order) => new(
        order.Id.ToString(), order.CustomerId.Value, order.Status.Name, order.Total);
}
```

---

## Middleware for Cross-Cutting Concerns

Request logging, authentication, exception handling, and correlation IDs belong in middleware — not in individual endpoints or services.

```csharp
// Program.cs — middleware pipeline order matters
app.UseExceptionHandler("/error");     // must be first: catches exceptions from downstream
app.UseHttpsRedirection();
app.UseAuthentication();
app.UseAuthorization();
app.UseRequestLogging();               // custom middleware: logs every request/response
app.MapControllers();                  // or app.MapGroup(...)...

// Global exception handler
app.MapGet("/error", (IExceptionHandlerFeature? feature) =>
{
    var error = feature?.Error;
    return error switch
    {
        OrderNotFoundException ex      => Results.NotFound(Error("ORDER_NOT_FOUND", ex.Message)),
        OrderValidationException ex    => Results.BadRequest(Error("VALIDATION_ERROR", ex.Message)),
        _                              => Results.Problem()
    };
});
```

---

## Validation at the Boundary

Validate input structure at the HTTP layer using FluentValidation or Data Annotations. Services trust their inputs for structure; they perform domain validation (business rules).

```csharp
// Register FluentValidation
builder.Services.AddValidatorsFromAssemblyContaining<CreateOrderRequestValidator>();

public class CreateOrderRequestValidator : AbstractValidator<CreateOrderRequest>
{
    public CreateOrderRequestValidator()
    {
        RuleFor(r => r.CustomerId).NotNull();
        RuleFor(r => r.Items).NotEmpty().WithMessage("Order must have at least one item");
        RuleForEach(r => r.Items).SetValidator(new LineItemRequestValidator());
    }
}

// Minimal API: validate before calling service
app.MapPost("/orders", async (
    [FromBody] CreateOrderRequest request,
    IValidator<CreateOrderRequest> validator,
    IOrderService orderService,
    CancellationToken ct) =>
{
    var validation = await validator.ValidateAsync(request, ct);
    if (!validation.IsValid)
        return Results.ValidationProblem(validation.ToDictionary());

    var result = await orderService.CreateOrderAsync(request, ct);
    return result.Match(
        order => Results.Created($"/orders/{order.Id}", OrderResponse.From(order)),
        error => error.ToHttpResult()
    );
});
```

---

## Cancellation Tokens

Pass `CancellationToken` through the entire call chain. Every async method that does I/O (HTTP, database, file) should accept and forward it.

```csharp
// Correct: CancellationToken flows from endpoint to repository
app.MapGet("/orders", async (IOrderService svc, CancellationToken ct) =>
    Results.Ok(await svc.GetAllAsync(ct)));

public async Task<IReadOnlyList<OrderResponse>> GetAllAsync(CancellationToken ct = default)
    => await _repo.GetAllAsync(ct);

public async Task<IReadOnlyList<Order>> GetAllAsync(CancellationToken ct = default)
    => await _db.Orders.ToListAsync(ct);
```
