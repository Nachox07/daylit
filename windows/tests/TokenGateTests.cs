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
}
