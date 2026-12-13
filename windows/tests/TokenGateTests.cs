using Xunit;

namespace Daylit.Tests;

/// Windows-side checks of the token rule. The shared decisions are in tests/parity/token-destination.json.
public class TokenGateTests {
    static TokenDestination D(string url, string? name = null) => TokenDestination.Create(url, name)!;

    [Fact]
    public void AddressesThatDifferOnlyInSpellingAreTheSame() {
        Assert.Equal(D("http://HA.example.local:8123/"), D("http://ha.example.local:8123"));
        Assert.Equal(D("http://ha.example.local"), D("http://ha.example.local:80"));
        Assert.NotEqual(D("http://ha.example.local:8123"), D("http://ha.example.local:8124"));
    }

    [Fact]
    public void ANoTokenDecisionDoesNotQueryCredentialManagerWhenAnAddressIsRemembered() {
        int asked = 0;
        TokenDestinationRule.Decide(D("http://ha.example.local"), D("http://ha.example.local"), () => { asked++; return true; });
        TokenDestinationRule.Decide(null, null, () => { asked++; return true; });
        Assert.Equal(0, asked);
    }

    [Fact]
    public void ATestUsesOnlyTheCredentialItReadNeverTheRunningToken() {
        var send = TokenDestinationRule.Decision.Send;
        Assert.Equal("own", TokenDestinationRule.TokenToSend(send, true, "own", "running"));
        Assert.Null(TokenDestinationRule.TokenToSend(send, true, null, "running"));
        Assert.Equal("running", TokenDestinationRule.TokenToSend(send, false, "own", "running"));
        foreach (var held in new[] { TokenDestinationRule.Decision.Ask, TokenDestinationRule.Decision.NoToken, TokenDestinationRule.Decision.Hold })
            Assert.Null(TokenDestinationRule.TokenToSend(held, false, "own", "running"));
    }

    [Fact]
    public void TheApprovalIsKeptInLocalDataNeverInTheRoamingProfile() {
        var local = Path.Combine(Path.GetTempPath(), "local");
        Assert.Equal(Path.Combine(local, "Daylit", "token-approval.json"), TokenApprovalStore.PathIn(local));
        Assert.DoesNotContain(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData) + Path.DirectorySeparatorChar, TokenApprovalStore.PathIn(local) + Path.DirectorySeparatorChar,
            StringComparison.OrdinalIgnoreCase);   // the roaming folder
    }

    [Fact]
    public void ASavedApprovalReadsBackAndGarbageApprovesNothing() {
        var d = D("https://ha.example.local:8123/ha", "spare");
        Assert.Equal(d, TokenApprovalStore.Parse(TokenApprovalStore.Serialize(d)));
        foreach (var bad in new[] { null, "", "not json", "{}", "[]", "{\"url\":\"ftp://x\"}" }) Assert.Null(TokenApprovalStore.Parse(bad));
    }

    [Fact]
    public async Task ThePushHandshakeDoesNotFollowARedirect() {
        int Free() { var l = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0); l.Start(); int p = ((System.Net.IPEndPoint)l.LocalEndpoint).Port; l.Stop(); return p; }
        int a = Free(), b = Free(), hitsB = 0;
        using var first = new System.Net.HttpListener(); first.Prefixes.Add($"http://127.0.0.1:{a}/");
        using var second = new System.Net.HttpListener(); second.Prefixes.Add($"http://127.0.0.1:{b}/");
        first.Start(); second.Start();
        _ = Task.Run(async () => { try { var c = await first.GetContextAsync(); c.Response.StatusCode = 302; c.Response.RedirectLocation = $"http://127.0.0.1:{b}/api/websocket"; c.Response.Close(); } catch { } });
        _ = Task.Run(async () => { try { var c = await second.GetContextAsync(); Interlocked.Increment(ref hitsB); c.Response.StatusCode = 400; c.Response.Close(); } catch { } });
        using var invoker = PushRule.NoRedirectInvoker();
        using var ws = new System.Net.WebSockets.ClientWebSocket();
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        await Assert.ThrowsAnyAsync<Exception>(() => ws.ConnectAsync(new Uri($"ws://127.0.0.1:{a}/api/websocket"), invoker, limit.Token));
        await Task.Delay(300);
        Assert.Equal(0, Volatile.Read(ref hitsB));
    }

    [Fact]
    public async Task ARestCallDoesNotFollowARedirectAndTheTokenStaysHome() {
        int Free() { var l = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0); l.Start(); int p = ((System.Net.IPEndPoint)l.LocalEndpoint).Port; l.Stop(); return p; }
        int a = Free(), b = Free(), hitsB = 0;
        using var first = new System.Net.HttpListener(); first.Prefixes.Add($"http://127.0.0.1:{a}/");
        using var second = new System.Net.HttpListener(); second.Prefixes.Add($"http://127.0.0.1:{b}/");
        first.Start(); second.Start();
        _ = Task.Run(async () => { try { var c = await first.GetContextAsync(); c.Response.StatusCode = 307; c.Response.RedirectLocation = $"http://127.0.0.1:{b}/api/template"; c.Response.Close(); } catch { } });
        _ = Task.Run(async () => { try { var c = await second.GetContextAsync(); Interlocked.Increment(ref hitsB); c.Response.Close(); } catch { } });
        using var client = HaErrorRule.NoRedirectClient(TimeSpan.FromSeconds(10));
        using var req = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{a}/api/template") { Content = new StringContent("{}") };
        req.Headers.Authorization = new("Bearer", "test-value");
        using var r = await client.SendAsync(req);
        await Task.Delay(300);
        Assert.Equal(307, (int)r.StatusCode);
        Assert.Equal(0, Volatile.Read(ref hitsB));
    }
}
