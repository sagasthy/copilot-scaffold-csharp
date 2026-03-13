---
name: legacy-modernization
description: "Safe migration patterns for WebForms, ASP.NET MVC 4/5, WCF, and ADO.NET codebases: strangler fig, anti-corruption layer, finding seams, characterization testing, migration priority. Use when planning or executing migration from legacy C# to ASP.NET Core, or adding new features alongside legacy flows."
---

# Legacy C# Modernization

## Strangler Fig: Add Alongside, Don't Rewrite In-Place

Route new traffic through new code while legacy code continues to handle existing flows. New behaviour grows around the legacy system until the old path can be removed safely.

```
// Migration trajectory for a legacy MVC 5 application
Phase 1: Legacy System.Web MVC controllers handle all /orders/** traffic
Phase 2: New ASP.NET Core app handles POST /api/v2/orders (new clients)
          Legacy MVC still handles all existing /orders/** routes
Phase 3: Core app handles all routes via reverse proxy
          Legacy app decommissioned
```

Never rewrite a working controller in-place. The rewrite is higher risk than a parallel implementation because you lose the ability to fall back.

```csharp
// Do NOT do this: modify the legacy controller with Core attributes
// Legacy MVC 5 controller
public class OrdersController : System.Web.Mvc.Controller
{
    // Wrong: mixing legacy and Core conventions
    [Microsoft.AspNetCore.Mvc.HttpPost]  // Core attribute in System.Web context — won't work
    public ActionResult CreateV2(CreateOrderRequest request) { ... }
}

// Do this: new Core endpoint at a new path, no changes to legacy code
// New ASP.NET Core minimal API
app.MapPost("/api/v2/orders", async (CreateOrderRequest request, IOrderService svc, CancellationToken ct) =>
{
    var result = await svc.CreateOrderAsync(request, ct);
    return result.Match(
        order => Results.Created($"/api/v2/orders/{order.Id}", OrderResponse.From(order)),
        error => error.ToHttpResult()
    );
});
```

---

## Anti-Corruption Layer: Wrap Legacy APIs

Before calling a legacy service, ADO.NET DataSet, or WCF proxy from new code, wrap it in a clean interface. This shields new code from legacy naming conventions, mutable DataSets, and fragile exception contracts.

```csharp
// Legacy WCF proxy you cannot change
var client = new OrderServiceClient();
DataSet result = client.GetOrders(customerId);  // DataSet — untyped, mutable, verbose

// Anti-corruption layer: clean interface
public interface IOrderPort
{
    Task<IReadOnlyList<OrderSummary>> GetOrdersByCustomerAsync(CustomerId customerId, CancellationToken ct = default);
}

// Adapter wraps the WCF call, translates DataSet to domain types
public sealed class WcfOrderAdapter : IOrderPort
{
    private readonly OrderServiceClient _client;

    public WcfOrderAdapter(OrderServiceClient client)
    {
        _client = client;
    }

    public async Task<IReadOnlyList<OrderSummary>> GetOrdersByCustomerAsync(
        CustomerId customerId, CancellationToken ct = default)
    {
        try
        {
            var dataSet = await Task.Run(() => _client.GetOrders(customerId.Value), ct);
            return dataSet.Tables["Orders"]
                .AsEnumerable()
                .Select(row => new OrderSummary(
                    OrderId.Parse(row.Field<string>("OrderId")!),
                    row.Field<decimal>("Total")))
                .ToList();
        }
        catch (FaultException ex)
        {
            throw new OrderRetrievalException($"WCF call failed for customer {customerId}", ex);
        }
    }
}

// New code only sees IOrderPort — no WCF types or DataSets cross the boundary
public class OrderService
{
    private readonly IOrderPort _orderPort;  // not OrderServiceClient
}
```

---

## ADO.NET DataSet → Typed Models

Legacy code often uses `DataSet` and `DataTable` as universal data containers. Wrap them at the boundary and never let them propagate into new code.

```csharp
// Legacy: DataSet flows through the entire application
public DataSet GetCustomerOrders(string customerId)
{
    using var conn = new SqlConnection(_connectionString);
    var adapter = new SqlDataAdapter("SELECT * FROM Orders WHERE CustomerId = @id", conn);
    adapter.SelectCommand.Parameters.AddWithValue("@id", customerId);
    var ds = new DataSet();
    adapter.Fill(ds);
    return ds;  // callers must know the column names by string — fragile
}

// Anti-corruption wrapper: read DataSet, emit domain types
public sealed class LegacyOrderDataAdapter
{
    public IReadOnlyList<Order> ReadOrders(DataSet ds)
    {
        if (!ds.Tables.Contains("Table")) return [];

        return ds.Tables["Table"]!
            .AsEnumerable()
            .Select(row => new Order(
                CustomerId.Of(row.Field<string>("CustomerId")!),
                [new LineItem(row.Field<string>("Sku")!, row.Field<int>("Quantity"))]))
            .ToList();
    }
}
```

---

## Find Seams Before Making Changes

A seam is a place in the code where behaviour can be changed without modifying the code at that point. Identify seams before touching legacy code.

Common seams in legacy C# codebases:
- `HttpContext.Current` access wrapped in a helper class — extract an interface
- `static` method calls — wrap in an instance class implementing an interface
- `new SqlConnection(...)` in the middle of a method — extract a repository
- `ConfigurationManager.AppSettings` — extract `IOptions<T>` or an `IConfigurationService`

```csharp
// Legacy code with no seams (static access, hardcoded connection)
public class OrderProcessor
{
    public void Process(int orderId)
    {
        var conn = new SqlConnection(ConfigurationManager.ConnectionStrings["db"].ConnectionString);
        // ... ADO.NET code ...
        var mailer = new SmtpClient("smtp.company.com");
        mailer.Send(/* ... */);
    }
}

// Introducing seams: extract interfaces, inject dependencies
public interface IOrderDataAccess
{
    Order GetOrder(int orderId);
    void MarkProcessed(int orderId);
}

public interface INotificationSender
{
    void SendProcessedConfirmation(string recipientEmail, int orderId);
}

public class OrderProcessor
{
    private readonly IOrderDataAccess _dataAccess;
    private readonly INotificationSender _notifier;

    public OrderProcessor(IOrderDataAccess dataAccess, INotificationSender notifier)
    {
        _dataAccess = dataAccess;
        _notifier = notifier;
    }

    public void Process(int orderId)
    {
        var order = _dataAccess.GetOrder(orderId);
        // ... business logic ...
        _dataAccess.MarkProcessed(orderId);
        _notifier.SendProcessedConfirmation(order.Email, orderId);
    }
}
```

---

## WebForms Code-Behind → Service

WebForms code-behind files mix HTTP event handling with business logic. Extract the business logic first; the code-behind becomes a thin shell.

```csharp
// Legacy: business logic tangled with WebForms lifecycle
public partial class CreateOrder : System.Web.UI.Page
{
    protected void btnSubmit_Click(object sender, EventArgs e)
    {
        if (string.IsNullOrEmpty(txtCustomerId.Text)) { /* ... */ }
        var conn = new SqlConnection(/* ... */);
        // 80 lines of logic
        lblConfirmation.Text = "Order created: " + orderId;
    }
}

// Step 1: extract business logic into a plain C# class
public class CreateOrderHandler
{
    private readonly IOrderRepository _repo;

    public CreateOrderHandler(IOrderRepository repo) { _repo = repo; }

    public OrderConfirmation Handle(CreateOrderCommand command)
    {
        var order = new Order(command.CustomerId, command.Items);
        _repo.Save(order);
        return new OrderConfirmation(order.Id);
    }
}

// Step 2: code-behind delegates
public partial class CreateOrder : System.Web.UI.Page
{
    private readonly CreateOrderHandler _handler = new(new SqlOrderRepository());

    protected void btnSubmit_Click(object sender, EventArgs e)
    {
        var command = new CreateOrderCommand(txtCustomerId.Text, ParseItems());
        var confirmation = _handler.Handle(command);
        lblConfirmation.Text = "Order created: " + confirmation.OrderId;
    }
}
```

---

## Test First, Then Migrate

Do not migrate untested legacy code. Characterization tests capture what the code actually does — including any unintentional behaviour that callers depend on.

Migration sequence for a legacy MVC 5 controller action:
1. Write characterization tests against the existing behaviour
2. Extract business logic into a plain C# class
3. Test the extracted class in isolation
4. Wire it into a new ASP.NET Core endpoint
5. Route new traffic to the Core endpoint; legacy still serves existing traffic
6. Monitor for behavioural differences
7. Remove the legacy path when confidence is high

```csharp
// Step 1: characterization test — captures existing behaviour as-is
[Fact]
public void LegacyCreateOrder_SetsConfirmationViewBag_WhenValid()
{
    var controller = new OrdersController(new SqlOrderRepository(TestConnectionString));
    var form = new OrderFormModel { CustomerId = "cust-1", Sku = "SKU-001", Quantity = 2 };

    var result = controller.Create(form) as ViewResult;

    result.Should().NotBeNull();
    result!.ViewBag.Confirmation.Should().NotBeNull();
}
```

---

## Never Break Working Legacy Code

If a legacy code path works and has users, do not break it. Parallel paths exist for a reason. Removing the old path comes last, after the new path has operated in production under real load.

Use feature flags to route traffic progressively:

```csharp
app.MapPost("/orders", async (CreateOrderRequest request, IFeatureManager features, ...) =>
{
    if (await features.IsEnabledAsync("UseNewOrderService"))
        return await HandleWithCoreService(request, orderService, ct);
    else
        return await HandleWithLegacyBridge(request, legacyBridge, ct);
});
```
