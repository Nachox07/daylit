using System.Runtime.InteropServices;
using Xunit;

namespace Daylit.Tests;

public class ColorUndoTests {
    [Fact] public void EnumTypeMatchesTheWindowsHeaderLayout() =>
        // ENUMTYPEW: 18 numbers after the device name, which sits after three numbers and padding: 96 bytes on x64, 88 on x86.
        Assert.Equal(IntPtr.Size == 8 ? 96 : 88, Marshal.SizeOf<EnumType>());

    [Fact] public void UndoRecordsSurviveAFileRoundTrip() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "nested", "color-undo.json");
        var records = new Dictionary<string, ColorUndoRecord> {
            [@"\\?\DISPLAY#DEL41B1#1"] = new() { PerUserWas = true, DefaultWas = "a.icm", Last = "b.icm", Added = ["b.icm"] } };
        Assert.True(ColorUndoStore.Save(path, records));
        var back = ColorUndoStore.Load(path);
        var r = back[@"\\?\display#del41b1#1"];   // device paths are compared without regard to case
        Assert.True(r.PerUserWas);
        Assert.Equal("a.icm", r.DefaultWas);
        Assert.Equal("b.icm", r.Last);
        Assert.Equal(["b.icm"], r.Added);
        Directory.Delete(dir, true);
    }

    [Fact] public void NoRecordsRemovesTheFile() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "color-undo.json");
        ColorUndoStore.Save(path, new() { ["x"] = new() });
        Assert.True(File.Exists(path));
        ColorUndoStore.Save(path, new());
        Assert.False(File.Exists(path));
        Directory.Delete(dir, true);
    }

    [Fact] public void AFileThatIsNotJsonGivesNoRecords() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "color-undo.json");
        File.WriteAllText(path, "not json");
        Assert.Empty(ColorUndoStore.Load(path));
        Directory.Delete(dir, true);
    }
}
