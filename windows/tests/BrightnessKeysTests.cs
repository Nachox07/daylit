using Xunit;

namespace Daylit.Tests;

public class BrightnessKeysTests {
    static readonly ushort[] None = [], Up = [BrightnessKeys.Up], Down = [BrightnessKeys.Down];

    [Fact]
    public void APressActsOnceAndTheReleaseDoesNothing() {
        Assert.True(BrightnessKeys.Pressed(None, Up));
        Assert.Null(BrightnessKeys.Pressed(Up, Up));      // the same report again while held
        Assert.Null(BrightnessKeys.Pressed(Up, None));    // release
        Assert.False(BrightnessKeys.Pressed(None, Down));
    }

    [Fact]
    public void HeldNamesTheDirectionStillDownAndNothingOnRelease() {
        Assert.True(BrightnessKeys.Held(Up));
        Assert.False(BrightnessKeys.Held(Down));
        Assert.Null(BrightnessKeys.Held(None));
        Assert.Null(BrightnessKeys.Held([(ushort)0x30]));
    }

    [Theory]
    [InlineData(0, 250)] [InlineData(1, 500)] [InlineData(2, 750)] [InlineData(3, 1000)]
    [InlineData(-1, 250)] [InlineData(9, 1000)]
    public void TheFirstRepeatWaitsTheSystemKeyboardDelay(int setting, int ms) => Assert.Equal(ms, KeyRepeat.DelayMs(setting));

    [Theory]
    [InlineData(0, 400)]    // 2.5 a second
    [InlineData(31, 33)]    // 30 a second
    [InlineData(-5, 400)] [InlineData(99, 33)]
    public void RepeatsComeAtTheSystemKeyboardSpeed(int speed, int ms) => Assert.Equal(ms, KeyRepeat.IntervalMs(speed));

    [Fact]
    public void ARepeatStopsAfterTheSafetyCap() {
        Assert.False(KeyRepeat.Expired(KeyRepeat.MaxHoldMs - 1));
        Assert.True(KeyRepeat.Expired(KeyRepeat.MaxHoldMs));
    }

    [Theory]
    [InlineData(0, 120)] [InlineData(30, 90)] [InlineData(120, 0)] [InlineData(500, 0)] [InlineData(-5, 120)]
    public void SdrWritesAreSpacedFromStartToStart(long tookMs, int waitMs) => Assert.Equal(waitMs, SdrWrites.WaitMs(tookMs));
}
