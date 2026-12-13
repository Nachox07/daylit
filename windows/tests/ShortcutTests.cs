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
    public void TheListHasNoUsbRowWithoutASwitch() {
        Assert.DoesNotContain(ShortcutList.Rows(true, true, null), r => r.Shortcut == FixedShortcut.Usb);
    }
}

public class ShortcutRecordingFocusTests {
    // A box starts recording when it takes the focus: the state after a sequence of focus moves and keys.
    static int? Recording(int clicked, params ShortcutKeyAction[] keys) {
        int? recording = clicked;
        foreach (var k in keys) {
            if (recording is not { } box) break;
            var to = ShortcutRecording.FocusAfter(k, box, 3);
            recording = to;
        }
        return recording;
    }

    [Fact]
    public void EscapeLeavesEveryBoxSoNothingIsRecording() {
        Assert.Null(Recording(0, ShortcutKeyAction.Cancel));
        Assert.Null(Recording(1, ShortcutKeyAction.Cancel));
        Assert.Null(Recording(2, ShortcutKeyAction.Cancel));
    }

    [Fact]
    public void KeysAfterEscapeRecordIntoNoBox() {
        // click Brighter, Escape, then a combination: no box has the focus, so none records it
        Assert.Null(Recording(0, ShortcutKeyAction.Cancel, ShortcutKeyAction.Record));
    }

    [Fact]
    public void TabMovesToTheNextBoxAndOutOfTheLast() {
        Assert.Equal(1, Recording(0, ShortcutKeyAction.MoveFocus));
        Assert.Null(Recording(2, ShortcutKeyAction.MoveFocus));
    }

    [Fact]
    public void RecordingKeepsTheFocusOnItsBox() => Assert.Equal(1, Recording(1, ShortcutKeyAction.Record, ShortcutKeyAction.RejectShift));
}
