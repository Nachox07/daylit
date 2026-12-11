using Xunit;

namespace Daylit.Tests;

public class ShortcutRuleTests {
    [Fact]
    public void DistinctCombinationsDoNotClash() {
        Assert.Null(ShortcutRule.Clash([(3, 0x21), (3, 0x22), (3, 0x44)]));
    }

    [Fact]
    public void TheFirstPairWithTheSameKeyAndModifiersIsReported() {
        var c = ShortcutRule.Clash([(3, 0x21), (3, 0x22), (3, 0x21)]);
        Assert.NotNull(c);
        Assert.Equal(0, c!.Value.Item1);
        Assert.Equal(2, c.Value.Item2);
    }

    [Fact]
    public void TheSameKeyWithOtherModifiersIsNotAClash() {
        Assert.Null(ShortcutRule.Clash([(3, 0x44), (2, 0x44)]));
    }
}

public class ShortcutListTests {
    [Fact]
    public void EachRowShowsTheKeyThatIsReallyRegistered() {
        foreach (var r in ShortcutList.Rows(true, null))
            Assert.Equal(ShortcutList.Key(r.Shortcut), Shortcut.Of(r.Shortcut).KeyText);
    }

    [Fact]
    public void NoFixedShortcutSharesItsKeysWithAnother() {
        var all = ShortcutList.Rows(true, null).Select(r => Shortcut.Of(r.Shortcut)).Select(s => (s.Mods, s.Vk)).ToList();
        Assert.Null(ShortcutRule.Clash(all));
    }

    [Fact]
    public void TheListHasNoUsbRowWithoutASwitch() {
        Assert.DoesNotContain(ShortcutList.Rows(true, null), r => r.Shortcut == FixedShortcut.Usb);
    }
}
