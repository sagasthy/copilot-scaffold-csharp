---
name: csharp-testing
description: "C# testing patterns: xUnit test structure, FluentAssertions, Moq for unit test isolation, WebApplicationFactory for integration tests, Testcontainers for database tests. Use when writing or reviewing tests, or deciding what level of isolation a test needs."
---

# C# Testing Standards

## xUnit Structure

Use xUnit. One test class per production class under test. Arrange/Act/Assert structure in every test.

```csharp
public class OrderServiceTests
{
    private readonly Mock<IOrderRepository> _orderRepo = new();
    private readonly Mock<ICustomerRepository> _customerRepo = new();
    private readonly OrderService _sut;

    public OrderServiceTests()
    {
        _sut = new OrderService(_orderRepo.Object, _customerRepo.Object);
    }

    [Fact]
    public async Task CreateOrderAsync_ReturnsOrder_WhenRequestIsValid()
    {
        // Arrange
        var customerId = CustomerId.New();
        var customer = new Customer(customerId, "Alice");
        var request = new CreateOrderRequest(customerId, [LineItem("SKU-1", 2)]);

        _customerRepo.Setup(r => r.FindAsync(customerId, default))
                     .ReturnsAsync(customer);
        _orderRepo.Setup(r => r.SaveAsync(It.IsAny<Order>(), default))
                  .ReturnsAsync((Order o, CancellationToken _) => o);

        // Act
        var result = await _sut.CreateOrderAsync(request);

        // Assert
        result.IsSuccess.Should().BeTrue();
        result.Value.CustomerId.Should().Be(customerId);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    public async Task CreateOrderAsync_ReturnsFailure_WhenQuantityIsNonPositive(int quantity)
    {
        var request = new CreateOrderRequest(CustomerId.New(), [LineItem("SKU-1", quantity)]);

        var result = await _sut.CreateOrderAsync(request);

        result.IsFailed.Should().BeTrue();
        result.Errors.Should().ContainSingle(e => e is OrderError.InvalidQuantity);
    }
}
```

---

## FluentAssertions

Use FluentAssertions for all assertions. Never use `Assert.Equal` or `Assert.True` directly — FluentAssertions produces readable failure messages and supports fluent chains.

```csharp
// Forbidden: xUnit built-in assertions
Assert.Equal(OrderStatus.Confirmed, order.Status);
Assert.True(order.LineItems.Count > 0);
Assert.Throws<InvalidOperationException>(() => order.Cancel());

// Correct: FluentAssertions
order.Status.Should().Be(OrderStatus.Confirmed);
order.LineItems.Should().NotBeEmpty();
order.Invoking(o => o.Cancel())
     .Should().Throw<InvalidOperationException>()
     .WithMessage("*already confirmed*");

// Collection assertions
orders.Should().HaveCount(2);
orders.Should().AllSatisfy(o => o.IsPaid.Should().BeTrue());
orders.Select(o => o.Status).Should().BeEquivalentTo(
    [OrderStatus.Pending, OrderStatus.Confirmed]);

// Async exception assertions
await sut.Invoking(s => s.CreateOrderAsync(emptyRequest))
         .Should().ThrowAsync<OrderValidationException>()
         .WithMessage("*items*");
```

---

## Moq: Unit Test Isolation

Inject dependencies as `Mock<T>` and call `.Object` when constructing the system under test. Do not use `new Mock<T>()` in every test method — create mocks once in the constructor or a shared fixture.

```csharp
// Setup: return a value
_customerRepo
    .Setup(r => r.FindAsync(customerId, It.IsAny<CancellationToken>()))
    .ReturnsAsync(customer);

// Setup: throw an exception
_orderRepo
    .Setup(r => r.SaveAsync(It.IsAny<Order>(), default))
    .ThrowsAsync(new DbUpdateException("Connection lost", new Exception()));

// Verify a call was made
_orderRepo.Verify(r => r.SaveAsync(It.Is<Order>(o => o.CustomerId == customerId), default), Times.Once);

// Verify a call was NOT made
_orderRepo.Verify(r => r.SaveAsync(It.IsAny<Order>(), default), Times.Never);
```

---

## Test Behavior, Not Implementation

Tests verify observable outputs for given inputs. They must not verify which internal methods are called, unless the call itself is the observable output (e.g., an email was sent, an event was raised).

```csharp
// Wrong: tests implementation details
[Fact]
public async Task CreateOrderAsync_CallsInventoryCheck()
{
    await _sut.CreateOrderAsync(validRequest);
    _inventoryService.Verify(s => s.CheckAsync(It.IsAny<Sku>()), Times.Once);  // implementation detail
}

// Correct: tests observable outcome
[Fact]
public async Task CreateOrderAsync_ReturnsFailure_WhenItemIsOutOfStock()
{
    _inventoryService.Setup(s => s.IsAvailableAsync(It.IsAny<Sku>(), default))
                     .ReturnsAsync(false);

    var result = await _sut.CreateOrderAsync(validRequest);

    result.IsFailed.Should().BeTrue();
    result.Errors.Should().ContainSingle(e => e is OrderError.InsufficientInventory);
}
```

Refactor-safe rule: rename a private method or change the internal implementation without changing behaviour — all tests should still pass.

---

## Integration Tests: `WebApplicationFactory`

Use `WebApplicationFactory<TEntryPoint>` for HTTP-layer integration tests. Register test doubles for external dependencies; use a real database (via Testcontainers) for data access.

```csharp
public class OrderEndpointTests : IClassFixture<WebApplicationFactory<Program>>
{
    private readonly HttpClient _client;

    public OrderEndpointTests(WebApplicationFactory<Program> factory)
    {
        _client = factory
            .WithWebHostBuilder(builder =>
            {
                builder.ConfigureServices(services =>
                {
                    // Replace external services with test doubles
                    services.AddSingleton<IPaymentGateway, FakePaymentGateway>();
                });
            })
            .CreateClient();
    }

    [Fact]
    public async Task PostOrder_Returns201_WithValidRequest()
    {
        var request = new CreateOrderRequest(CustomerId.New(), [LineItem("SKU-1", 2)]);

        var response = await _client.PostAsJsonAsync("/orders", request);

        response.StatusCode.Should().Be(HttpStatusCode.Created);
        var order = await response.Content.ReadFromJsonAsync<OrderResponse>();
        order!.Status.Should().Be("Confirmed");
    }

    [Fact]
    public async Task PostOrder_Returns400_WhenItemsEmpty()
    {
        var request = new CreateOrderRequest(CustomerId.New(), []);

        var response = await _client.PostAsJsonAsync("/orders", request);

        response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
    }
}
```

---

## Testcontainers for Database Tests

Use Testcontainers for repository-layer tests. Never mock the database — mock/prod divergence causes production failures.

```csharp
public class OrderRepositoryTests : IAsyncLifetime
{
    private readonly PostgreSqlContainer _postgres = new PostgreSqlBuilder()
        .WithImage("postgres:15")
        .Build();

    private AppDbContext _db = null!;
    private OrderRepository _sut = null!;

    public async Task InitializeAsync()
    {
        await _postgres.StartAsync();

        var options = new DbContextOptionsBuilder<AppDbContext>()
            .UseNpgsql(_postgres.GetConnectionString())
            .Options;

        _db = new AppDbContext(options);
        await _db.Database.MigrateAsync();
        _sut = new OrderRepository(_db);
    }

    public async Task DisposeAsync() => await _postgres.DisposeAsync();

    [Fact]
    public async Task FindByCustomerIdAsync_ReturnsOrders_ForExistingCustomer()
    {
        var customerId = CustomerId.New();
        _db.Orders.Add(new Order(customerId, [LineItem("SKU-1", 1)]));
        await _db.SaveChangesAsync();

        var orders = await _sut.FindByCustomerIdAsync(customerId);

        orders.Should().HaveCount(1);
        orders[0].CustomerId.Should().Be(customerId);
    }
}
```

---

## Test Coverage Targets

Cover three cases for every meaningful method:
1. Happy path — valid input, expected output
2. Edge case — boundary values, empty collections, zero amounts
3. Domain error case — invalid input, missing entity, violated constraint

## Test Method Naming

Use the pattern: `MethodName_ExpectedResult_WhenCondition`

- `CreateOrderAsync_ReturnsOrder_WhenRequestIsValid`
- `CreateOrderAsync_ReturnsFailure_WhenCustomerNotFound`
- `FindByCustomerIdAsync_ReturnsEmpty_WhenNoOrdersExist`
