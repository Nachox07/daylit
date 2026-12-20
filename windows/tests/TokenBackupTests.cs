using Xunit;

namespace Daylit.Tests;

public class TokenBackupTests {
    [Fact]
    public void ALiveCredentialWinsAndIsNeverReplacedByTheBackup() {
        Assert.Equal(new TokenBackupRule.Outcome("live", false), TokenBackupRule.Decide("live", "old"));
    }

    [Fact]
    public void AMissingCredentialIsRestoredFromTheBackup() {
        Assert.Equal(new TokenBackupRule.Outcome("saved", true), TokenBackupRule.Decide(null, " saved\n"));
    }

    [Fact]
    public void AnUnreadableCredentialIsKeptAsIsAndNotWrittenOver() {
        Assert.Equal(new TokenBackupRule.Outcome("", false), TokenBackupRule.Decide("", "saved"));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("  ")]
    public void NothingToRestoreWithoutAUsableBackup(string? backup) {
        Assert.Equal(new TokenBackupRule.Outcome(null, false), TokenBackupRule.Decide(null, backup));
    }

    [Theory]
    [InlineData("daylit-home-assistant", "token-daylit-home-assistant.bin")]
    [InlineData("..\\x/y:z", "token-___x_y_z.bin")]
    [InlineData("", "token-.bin")]
    public void TheBackupFileNameCannotLeaveTheFolder(string name, string file) {
        Assert.Equal(file, TokenBackupRule.FileName(name));
    }
}
