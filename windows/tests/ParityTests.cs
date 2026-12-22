// The shared cases in tests/parity/: the macOS tests run the same files (mac/Tests/DaylitCoreTests/ParityTests.swift),
// so the two apps cannot drift apart on these rules. CONTRIBUTING.md → Shared test cases says how to add one.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Xunit;

namespace Daylit.Tests;

public class ParityTests {
    static readonly string Dir = Path.Combine(AppContext.BaseDirectory, "parity");

    /// Each file in tests/parity and the function that runs one of its cases (`fn`, `in`) → the result as JSON.
    static readonly Dictionary<string, Func<string, JsonObject, JsonNode?>> Runners = new() {
        ["update.json"] = Update, ["ha-numbers.json"] = HaNumbers, ["levels.json"] = Levels, ["hold.json"] = HoldCases,
        ["config-load.json"] = ConfigCases, ["config-edit.json"] = ConfigEdit, ["suggest.json"] = SuggestCases,
        ["ha-cache.json"] = HaCache,
        ["read-state.json"] = ReadStateCases,
        ["write-commit.json"] = WriteCommitCases,
        ["color.json"] = ColorCases,
        ["inputs.json"] = Inputs,
        ["volume.json"] = VolumeCases,
        ["display-off.json"] = DisplayOffCases,
        ["dim-below.json"] = DimBelowCases,
        ["soft-dim.json"] = SoftDimCases,
        ["warmth.json"] = WarmthCases,
        ["motion.json"] = MotionCases,
        ["shortcuts.json"] = ShortcutCases,
        ["sleep-screens.json"] = SleepScreensCases,
        ["push-status.json"] = PushStatusCases,
        ["action-feedback.json"] = ActionFeedbackCases,
        ["config-keys.json"] = ConfigKeys,
        ["token-destination.json"] = TokenDestinationCases,
        ["redirects.json"] = RedirectCases,
        ["config-roundtrip.json"] = ConfigRoundTrip,
        ["numeric-inputs.json"] = NumericInputs,
        ["cli-args.json"] = CliArgsCases,
        ["audio.json"] = AudioCases,
        ["audio-setup.json"] = AudioSetupCases,
    };

    /// Catch fixtures that are missing or have no runner.
    [Fact]
    public void EverySharedCase() {
        var files = Directory.GetFiles(Dir, "*.json").Select(f => Path.GetFileName(f)!).Order(StringComparer.Ordinal).ToList();
        Assert.NotEmpty(files);
        Assert.Equal(Runners.Keys.Order(StringComparer.Ordinal), files);
        var failures = new List<string>();
        foreach (var f in files) failures.AddRange(Run(f));
        Assert.True(failures.Count == 0, string.Join("\n", failures));
    }

    static List<string> Run(string file) {
        var root = JsonNode.Parse(File.ReadAllText(Path.Combine(Dir, file)))!.AsObject();
        var cases = root["cases"]!.AsArray();
        Assert.NotEmpty(cases);
        var failures = new List<string>();
        foreach (var c in cases.Select(x => x!.AsObject())) {
            string name = (string?)c["name"] ?? "?", fn = (string?)c["fn"] ?? "?";
            try {
                var got = Runners[file](fn, c["in"]?.AsObject() ?? new JsonObject());
                if (!Same(c["out"], got)) failures.Add($"{file}: {name}: expected {Show(c["out"])}, got {Show(got)}");
            } catch (Exception e) {
                failures.Add($"{file}: {name}: {e.GetType().Name}: {e.Message}");
            }
        }
        return failures;
    }

    sealed class UnknownFunction(string fn) : Exception($"no runner for fn \"{fn}\"");

    // MARK: the areas

    static JsonNode? Update(string fn, JsonObject i) => fn switch {
        "isNewer" => UpdateCheck.IsNewer(Str(i["a"]), Str(i["b"])),
        "parse" => UpdateCheck.Parse(Str(i["s"])) is { } p ? new JsonArray(p.Select(n => (JsonNode)n).ToArray()) : null,
        "isDevBuild" => UpdateCheck.IsDevBuild(OptStr(i["v"])),
        "versionLine" => UpdateCheck.VersionLine(OptStr(i["v"])),
        "releasePage" => UpdateCheck.ReleasePage(OptStr(i["v"])),
        "due" => UpdateCheck.Due(OptNum(i["elapsed"])),
        _ => throw new UnknownFunction(fn),
    };

    static JsonNode? HaNumbers(string fn, JsonObject i) {
        switch (fn) {
            case "bound":
                double v = Num(i["v"]);
                return Str(i["kind"]) switch {
                    "elevation" => HaBounds.Elevation(v), "position" => HaBounds.Position(v), "brightness" => HaBounds.Brightness(v),
                    "saturation" => HaBounds.Saturation(v), "reading" => HaBounds.Reading(v), "age" => HaBounds.Age(v),
                    var k => throw new UnknownFunction("bound " + k),
                };
            case "row": return Arr(HaBounds.Row(Nums(i["r"])));
            case "lightsNote": return Rules.LightsNote(Bool(i["lights"]), Num(i["bri"]), Num(i["sat"]));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? Levels(string fn, JsonObject i) {
        var t = new Tuning();
        switch (fn) {
            case "target":
                double elev = Num(i["elev"]);
                return Rules.Target(Nums(i["levels"]), Num(i["pos"]), Bool(i["lights"]), t.Fraction(elev), t, elev < t.LightsBoostSunBelow,
                                    OptNum(i["light"]) ?? 1);
            case "blindPosition": return Rules.BlindPosition(Num(i["reported"]), OptNum(i["last"]));
            case "clampLevel": return Rules.ClampLevel(Num(i["v"]));
            case "automaticNow": return Rules.AutomaticNow(Bool(i["hasSwitch"]), OptBool(i["fromHA"]), OptBool(i["lastFromHA"]), Bool(i["local"]));
            case "automaticFallback": return Rules.AutomaticFallback(Bool(i["hasSwitch"]), OptBool(i["lastFromHA"]), Bool(i["local"]), OptBool(i["pending"]));
            case "autoVerdict": {
                var pn = i["pending"] as JsonObject;
                var v = Rules.AutoVerdictFor(OptBool(i["fromHA"]), pn == null ? null : new AutoPending(Bool(pn["value"]), Bool(pn["delivered"]), OptNum(pn["changedAt"]) ?? 0), OptNum(i["readStarted"]) ?? double.PositiveInfinity);
                return new JsonObject { ["auto"] = v.Auto, ["pending"] = v.Pending is { } vp ? new JsonObject { ["value"] = vp.Value, ["delivered"] = vp.Delivered } : null, ["push"] = v.Push };
            }
            case "storedAutomatic": return Rules.StoredAutomatic(OptBool(i["value"]), OptStr(i["entity"]), OptStr(i["configured"]));
            case "roomLights": return Rules.RoomLights(Bool(i["reported"]), Bool(i["fromHA"]), OptBool(i["last"]), Bool(i["hasNightLights"]));
            case "offsetWeight": return Rules.OffsetWeight(Num(i["sun"]), Num(i["setAt"]), OptNum(i["age"]));
            case "userLevelWins": return Rules.UserLevelWins(OptInt(i["atRead"]), OptInt(i["now"]), Bool(i["held"]));
            case "levelToDecideOn": return Rules.LevelToDecideOn(OptInt(i["read"]), OptInt(i["atRead"]), OptInt(i["model"]), Bool(i["held"]));
            case "levelAfterWrite": return Rules.LevelAfterWrite(OptInt(i["new"]), Bool(i["ok"]), OptInt(i["atStart"]), OptInt(i["now"]), Bool(i["held"]));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? DimBelowCases(string fn, JsonObject i) {
        switch (fn) {
            case "split":
                var (hardware, factor) = DimBelow.Split(Num(i["scale"]), Num(i["dimBelow"]));
                return new JsonObject { ["hardware"] = hardware, ["factor"] = factor };
            case "scale": return DimBelow.Scale(Int(i["hardware"]), Num(i["factor"]), Num(i["dimBelow"]));
            case "roundTrip":
                return Nums(i["dimBelows"]).All(d => Enumerable.Range(0, 101).All(s => {
                    var (h, f) = DimBelow.Split(s, d);
                    return DimBelow.Scale(h, f, d) == s;
                }));
            case "effective": return DimBelow.Effective(OptNum(i["v"]));
            case "nextAfterRefusal": return DimBelow.NextAfterRefusal(Num(i["dimBelow"]));
            case "parseField":
                var (ok, value) = DimBelow.ParseField(Str(i["text"]));
                return new JsonObject { ["ok"] = ok, ["value"] = value };
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? WarmthCases(string fn, JsonObject i) {
        static JsonNode Rgb((double r, double g, double b) f) => new JsonObject { ["r"] = f.r, ["g"] = f.g, ["b"] = f.b };
        switch (fn) {
            case "retryDue": return Warmth.RetryDue(OptNum(i["failedAt"]), Num(i["now"]));
            case "shouldWrite": return Warmth.ShouldWrite(Num(i["next"]), Num(i["written"]), Bool(i["held"]), Bool(i["tintHeld"]), Bool(i["eased"]));
            case "elevation": return Warmth.Elevation(OptNum(i["location"]), OptNum(i["home"]), OptNum(i["homeAge"]));
            case "effective": return Warmth.Effective(OptNum(i["v"]));
            case "amount": return Warmth.Amount(Num(i["elevation"]), Bool(i["nightOnly"]));
            case "degree": return Warmth.Degree(OptNum(i["strength"]), Num(i["amount"]));
            case "factors": return Rgb(Warmth.Factors(Num(i["degree"])));
            case "step": return Warmth.Step(Num(i["current"]), Num(i["target"]), Num(i["seconds"]));
            case "changed": return Warmth.Changed(Num(i["applied"]), Num(i["next"]));
            case "tableFactors": return Rgb(Warmth.TableFactors(Num(i["dim"]), Num(i["degree"])));
            case "monotonic":
                return i["nightOnly"]!.AsArray().All(n => {
                    bool night = (bool)n!;
                    double last = 0;
                    for (int k = 0; k <= 120; k++) {
                        double a = Warmth.Amount(30 - k * 0.5, night);
                        if (a < last) return false;
                        last = a;
                    }
                    return last == 1;
                });
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? PushStatusCases(string fn, JsonObject i) {
        switch (fn) {
            case "every": return PushRule.Every(Num(i["seconds"]));
            case "statusLine":
                var source = Str(i["source"]) == "homeAssistant" ? Source.HomeAssistant : Str(i["source"]) == "sun" ? Source.Sun : Source.Off;
                return PushRule.StatusLine(OptBool(i["push"]), source, Bool(i["auto"]), Bool(i["paused"]), Bool(i["hasMonitors"]), Bool(i["tokenStored"]),
                    Bool(i["addressApproved"]), Bool(i["rejected"]), Bool(i["connected"]), Bool(i["onBattery"]), Num(i["pollSeconds"]), Num(i["batteryPollSeconds"]));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? SoftDimCases(string fn, JsonObject i) {
        switch (fn) {
            case "factor": return SoftDim.Factor(Num(i["scale"]), Num(i["depth"]));
            case "scale": return SoftDim.Scale(Num(i["factor"]), Num(i["depth"]));
            case "roundTrip":
                return Nums(i["depths"]).All(d => Enumerable.Range(0, 101).All(s => SoftDim.Scale(SoftDim.Factor(s, d), d) == s));
            case "nextAfterRefusal": return SoftDim.NextAfterRefusal(Num(i["depth"]));
            case "noHardware": return SoftDim.NoHardware(Int(i["failedReads"]), Bool(i["readable"]), Bool(i["writeOnly"]), Bool(i["writeFailing"]), Bool(i["latched"]));
            case "startLevel": return SoftDim.StartLevel(OptInt(i["lastSet"]));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? ActionFeedbackCases(string fn, JsonObject i) => fn switch {
        "inputFailed" => ActionFeedback.InputFailed(Str(i["monitor"]), Str(i["input"])),
        "volumeFailed" => ActionFeedback.VolumeFailed(Str(i["monitor"])),
        "pictureFailed" => ActionFeedback.PictureFailed(Bool(i["turningOn"]), Str(i["monitor"]), OptStr(i["reason"])),
        "duplicateScreen" => ActionFeedback.DuplicateScreen(Str(i["monitor"])),
        "screenUnclear" => ActionFeedback.ScreenUnclear,
        "canTellAgain" => ActionFeedback.CanTellAgain(i["secondsSinceLast"] is null ? null : Num(i["secondsSinceLast"]), new string('x', Int(i["length"]))),
        "holdSeconds" => ActionFeedback.HoldSeconds(new string('x', Int(i["length"]))),
        _ => throw new UnknownFunction(fn),
    };

    static JsonNode? MotionCases(string fn, JsonObject i) {
        static double R6(double v) => Math.Round(v, 6, MidpointRounding.AwayFromZero);
        switch (fn) {
            case "constant":
                switch (Str(i["name"])) {
                    case "glideSeconds": return Motion.GlideSeconds;
                    case "fadeInSeconds": return Motion.FadeInSeconds;
                    case "holdSeconds": return Motion.HoldSeconds;
                    case "fadeOutSeconds": return Motion.FadeOutSeconds;
                    case "curve": return new JsonArray(Motion.X1, Motion.Y1, Motion.X2, Motion.Y2);
                    default: throw new UnknownFunction("constant " + Str(i["name"]));
                }
            case "ease": return R6(Motion.Ease(Num(i["t"])));
            case "glides": return Motion.Glides(Num(i["from"]), Num(i["to"]));
            case "shown": return R6(Motion.Shown(Num(i["from"]), Num(i["to"]), Num(i["elapsed"])));
            default: throw new UnknownFunction(fn);
        }
    }

    static Hold HoldIn(JsonNode? n) {
        var s = n as JsonObject ?? new JsonObject();
        return new Hold(OptNum(s["remoteSeen"]), OptInt(s["lastSet"]), OptInt(s["lastTarget"]), OptInt(s["offset"]), OptNum(s["offsetSun"]),
                        OptNum(s["offsetAt"]), OptNum(s["remoteValue"]));
    }

    static JsonObject HoldOut(Hold st) => new() {
        ["lastSet"] = st.LastSet, ["lastTarget"] = st.LastTarget, ["remoteSeen"] = st.RemoteSeen, ["remoteValue"] = st.RemoteValue,
        ["offset"] = st.Offset, ["offsetSun"] = st.OffsetSun, ["offsetAt"] = st.OffsetAt,
    };

    /// Days are whole UTC days of the time, so the cases do not depend on the machine's time zone.
    static int UtcDay(double t) => (int)Math.Floor(t / 86400);

    static JsonNode? HoldCases(string fn, JsonObject i) {
        (double, double)? place = i["place"] is JsonObject p ? (Num(p["lat"]), Num(p["lon"])) : null;   // optional in every case
        if (fn == "offsetExpired") {
            return Rules.OffsetExpired(HoldIn(i["state"]), Num(i["now"]), Num(i["sun"]), UtcDay, place);
        }
        if (fn is not ("decide" or "slider")) throw new UnknownFunction(fn);
        var hold = HoldIn(i["state"]);
        (double, double)? remote = i["remote"] is JsonObject r ? (Num(r["value"]), Num(r["changed"])) : null;
        var step = Rules.Decide(Int(i["current"]), Int(i["want"]), remote, hold, Bool(i["auto"]), Bool(i["here"]), Num(i["sun"]), Bool(i["touched"]),
                                Bool(i["dragging"]), Num(i["now"]), UtcDay, place);
        if (fn == "slider") return step.Current;   // what the slider shows after the tick
        return new JsonObject {
            ["write"] = step.Write, ["remote"] = step.Remote, ["applied"] = step.Applied, ["manual"] = step.Manual,
            ["state"] = HoldOut(step.State),
        };
    }

    /// `level`: the new slider level the tick decided (null: none).
    static JsonNode? WriteCommitCases(string fn, JsonObject i) {
        if (fn != "writeCommit") throw new UnknownFunction(fn);
        if (Rules.WriteCommit(HoldIn(i["state"]), OptInt(i["level"]), HoldIn(i["before"]), Bool(i["ok"]), Bool(i["clearedMeanwhile"]),
                              Bool(i["controlChanged"]), OptInt(i["levelAtStart"]), OptInt(i["levelNow"]), Bool(i["held"]),
                              fromRemote: OptInt(i["remote"]) != null, sameHelper: OptBool(i["sameHelper"]) ?? true) is not { } c) return null;
        return new JsonObject { ["state"] = HoldOut(c.State), ["level"] = c.Level, ["carryRemote"] = c.CarryRemote };
    }

    static JsonNode? Inputs(string fn, JsonObject i) {
        var configured = (i["configured"]?.AsArray() ?? new JsonArray())
            .Select(c => c is JsonObject o ? new InputConfig { Value = OptNum(o["value"]), Name = OptStr(o["name"]) } : null).ToList();
        List<int>? listed = IsNull(i["listed"]) ? null : i["listed"]!.AsArray().Select(Int).ToList();
        JsonNode Out(List<InputChoice> l) => new JsonArray(l.Select(c => (JsonNode)new JsonObject { ["value"] = c.Value, ["name"] = c.Name }).ToArray());
        switch (fn) {
            case "capabilities": return InputRule.Capabilities(Str(i["text"])) is { } l ? new JsonArray(l.Select(n => (JsonNode)n).ToArray()) : null;
            case "menuIsFlat": return InputRule.MenuIsFlat(Int(i["monitorCount"]));
            case "menuLabels": return new JsonArray(InputRule.MenuLabels((i["labels"]?.AsArray() ?? new JsonArray()).Select(Str).ToList()).Select(l => (JsonNode)l).ToArray());
            case "choices": return Out(InputRule.Choices(listed, configured));
            case "target": return InputRule.Target(OptInt(i["switchTo"]), InputRule.Choices(listed, configured));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? ShortcutCases(string fn, JsonObject i) {
        switch (fn) {
            case "rows":
                return new JsonArray(ShortcutList.Rows(Bool(i["inputSwitching"]), Bool(i["volume"]), OptStr(i["usbName"]))
                    .Select(r => (JsonNode)new JsonArray(r.Title, ShortcutList.Key(r.Shortcut), r.Available, r.Note)).ToArray());
            case "powerTarget":
                var t = ShortcutList.PowerTarget(Int(i["heldOff"]), i["candidates"]!.AsArray().Select(Int).ToList(), OptInt(i["focused"]), OptInt(i["targetShown"]), OptInt(i["targetHeld"]));
                return t is null ? null : t < 0 ? new JsonObject { ["restore"] = -t - 1 } : (JsonNode)t.Value;
            case "keyAction":
                var a = ShortcutList.KeyActionFor(Int(i["heldOff"]), OptInt(i["targetShown"]), OptInt(i["targetHeld"]));
                return a.Kind switch {
                    ShortcutList.KeyKind.RestoreAll => "restoreAll", ShortcutList.KeyKind.ByFocus => "byFocus",
                    ShortcutList.KeyKind.Restore => new JsonObject { ["restore"] = a.Index }, _ => new JsonObject { ["turnOff"] = a.Index },
                };
            case "turnOffDetail": return ShortcutList.TurnOffDetail(OptStr(i["name"]));
            case "targetIndex":
                return TurnOffTarget.Index(OptStr(i["target"]), OptStr(i["label"]), i["others"]!.AsArray().Select(Str).ToList(), i["names"]!.AsArray().Select(Str).ToList());
            case "targetValue": return TurnOffTarget.Value(OptStr(i["match"]), Str(i["name"]));
            case "recordKey": {
                var kind = Str(i["key"]) switch { "escape" => ShortcutKeyKind.Escape, "tab" => ShortcutKeyKind.Tab, "modifier" => ShortcutKeyKind.Modifier, _ => ShortcutKeyKind.Other };
                var act = ShortcutRecording.Classify(kind, Bool(i["ctrl"]), Bool(i["alt"]), Bool(i["shift"]), Bool(i["meta"]), Bool(i["altCounts"]));
                return act switch {
                    ShortcutKeyAction.Record => "record", ShortcutKeyAction.Cancel => "cancel", ShortcutKeyAction.MoveFocus => "moveFocus",
                    ShortcutKeyAction.Ignore => "ignore", ShortcutKeyAction.RejectShift => "rejectShift", _ => "rejectNoModifier",
                };
            }
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? AudioCases(string fn, JsonObject i) {
        static AudioConfig Audio(JsonNode? n) => AudioConfig.Parse(JsonSerializer.SerializeToElement(n));
        if (fn == "validate") return new JsonArray(AudioPriority.Validate(Audio(i["audio"])).Select(x => (JsonNode)x).ToArray());
        var d = Str(i["direction"]) == "input" ? AudioDirection.Input : AudioDirection.Output;
        static AudioDevice Device(JsonNode? n) => new(Str(n!["name"]), Str(n["uid"]), Enum.Parse<AudioTransport>(Str(n["transport"]), ignoreCase: true));
        if (fn == "logLine") return AudioPriority.LogLine(d, OptStr(i["from"]), Device(i["to"]), Str(i["reason"]));
        var list = Audio(new JsonObject { ["inputs"] = i["list"]!.DeepClone() }).List(AudioDirection.Input);
        var w = i["world"]!.AsObject();
        var world = new AudioWorld {
            Inputs = w["inputs"]!.AsArray().Select(Device).ToList(), Outputs = w["outputs"]!.AsArray().Select(Device).ToList(),
            Usb = w["usb"]?.AsArray().Select(Str).ToList(),
            LidClosed = Bool(w["lidClosed"]), Host = Str(w["host"]),
        };
        switch (fn) {
            case "report":
                return new JsonArray(AudioPriority.Report(d, list, world).Select(r => (JsonNode)new JsonObject {
                    ["device"] = r.Device?.Uid, ["eligible"] = r.Eligible, ["why"] = r.Why }).ToArray());
            case "decide":
                var pick = AudioPriority.Decide(d, list, world, OptStr(i["current"]));
                return pick.Device is { } dev ? new JsonObject { ["use"] = dev.Uid, ["entry"] = pick.Entry, ["reason"] = pick.Reason }
                                              : new JsonObject { ["noChange"] = pick.Reason };
            case "stayLine": return AudioPriority.StayLine(d, OptStr(i["current"]), AudioPriority.Report(d, list, world));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? AudioSetupCases(string fn, JsonObject i) {
        static AudioDirection Direction(JsonNode? n) => Str(n) == "input" ? AudioDirection.Input : AudioDirection.Output;
        static AudioDevice Device(JsonNode? n) => new(Str(n!["name"]), Str(n["uid"]), Enum.Parse<AudioTransport>(Str(n["transport"]), ignoreCase: true));
        static AudioEntry[] List(JsonNode? n) => AudioConfig.Parse(JsonSerializer.SerializeToElement(new JsonObject { ["inputs"] = n!.DeepClone() })).List(AudioDirection.Input);
        static JsonArray Texts(IEnumerable<string> l) => new(l.Select(x => (JsonNode)x).ToArray());
        switch (fn) {
            case "statuses": {
                var w = i["world"]!.AsObject();
                var world = new AudioWorld {
                    Inputs = w["inputs"]!.AsArray().Select(Device).ToList(), Outputs = w["outputs"]!.AsArray().Select(Device).ToList(),
                    Usb = w["usb"]!.AsArray().Select(Str).ToList(), LidClosed = Bool(w["lidClosed"]), Host = Str(w["host"]),
                };
                var reports = AudioPriority.Report(Direction(i["direction"]), List(i["list"]), world);
                return Texts(AudioSetup.Statuses(reports, OptStr(i["current"])).Select(s => s.Text));
            }
            case "rows": {
                var draft = new AudioDraft(Str(i["file"]));
                return new JsonObject {
                    ["rows"] = new JsonArray(draft.Rows(Direction(i["direction"])).Select((r, n) => (JsonNode)new JsonObject {
                        ["title"] = AudioSetup.Title(r.Entry, n), ["extras"] = Texts(AudioSetup.Extras(r)),
                        ["usbEditable"] = AudioSetup.UsbEditable(r), ["usb"] = AudioSetup.UsbId(r.Entry) }).ToArray()),
                    ["problem"] = draft.Problem != null, ["problems"] = draft.Problems().Count,
                };
            }
            case "usbChoices": {
                var attached = i["attached"]!.AsArray().Select(d => new AudioUsbDevice(Str(d!["id"]), Str(d["name"]))).ToList();
                return new JsonArray(AudioSetup.UsbChoices(attached, OptStr(i["current"])).Select(c => (JsonNode)new JsonObject { ["id"] = c.Id, ["title"] = c.Title }).ToArray());
            }
            case "addable":
                return Texts(AudioSetup.Addable(i["devices"]!.AsArray().Select(Device).ToList(), List(i["list"])).Select(d => d.Uid));
            case "save": {
                var draft = new AudioDraft(Str(i["file"]));
                foreach (var op in i["ops"]!.AsArray()) {
                    var d = Direction(op!["direction"]);
                    switch (Str(op["op"])) {
                        case "add": draft.Add(d, Str(op["name"])); break;
                        case "remove": draft.Remove(d, Int(op["index"])); break;
                        case "move": draft.Move(d, Int(op["index"]), Int(op["by"])); break;
                        case "usb": draft.SetUsb(d, Int(op["index"]), OptStr(op["id"])); break;
                        default: throw new UnknownFunction(Str(op["op"]));
                    }
                }
                if (!draft.AnyChanged) return Str(i["file"]);
                try { return ConfigPatch.SetAudio(draft, Str(i["file"])); } catch (InvalidDataException) { return new JsonObject { ["refused"] = true }; }
            }
            case "conflicts":
                return Texts(ConfigPatch.Conflicts([], Str(i["base"]), Str(i["current"]), usbDirty: false, i["keys"]!.AsArray().Select(Str).ToList()).Select(c => c.Label));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? CliArgsCases(string fn, JsonObject i) {
        var args = i["args"]!.AsArray().Select(Str).ToArray();
        if (fn is not ("mac" or "windows")) throw new UnknownFunction(fn);
        return CliArgs.Classify(args, windows: fn == "windows") switch {
            CliDecision.App => "app", CliDecision.Command => "command", _ => "usage" };
    }

    static JsonNode? VolumeCases(string fn, JsonObject i) {
        HashSet<int>? listed = IsNull(i["listed"]) ? null : i["listed"]!.AsArray().Select(Int).ToHashSet();
        switch (fn) {
            case "features": return InputRule.Features(Str(i["text"])) is { } f ? new JsonArray(f.OrderBy(n => n).Select(n => (JsonNode)n).ToArray()) : null;
            case "offered": return VolumeRule.Offered(listed, Bool(i["readable"]));
            case "raw": return VolumeRule.Raw(Int(i["percent"]), Int(i["max"]));
            case "percent": return VolumeRule.Percent(Int(i["raw"]), Int(i["max"]));
            case "pressed": return VolumeRule.Pressed(Int(i["current"]), Bool(i["up"]));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? SleepScreensCases(string fn, JsonObject i) {
        switch (fn) {
            case "delay": return SleepScreensRule.Delay(OptNum(i["configured"]));
            case "keyDuringWake": return SleepScreensRule.KeyDuringWake(OptNum(i["keyAgo"]), Num(i["sinceWake"]));
            case "sleepAgain": return SleepScreensRule.ShouldSleepAgain(Num(i["wokeAfter"]), Bool(i["keyPressed"]), Bool(i["retried"]));
            case "deviceWake": {
                var w = new DeviceWake(Bool(i["enabled"])); var woke = new JsonArray();
                foreach (var s in (i["steps"]?.AsArray() ?? new JsonArray()).OfType<JsonObject>()) {
                    switch (Str(s["op"])) {
                        case "sleep": w.SleepBegan(); break;
                        case "wake": w.SleepEnded(); break;
                        case "removed": w.Removed(Str(s["id"]), OptNum(s["at"]) ?? 0); break;
                        case "added": woke.Add(w.Added(Str(s["id"]))); break;
                        default: throw new UnknownFunction(Str(s["op"]));
                    }
                }
                return woke;
            }
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? DisplayOffCases(string fn, JsonObject i) {
        List<string> Strings(JsonNode? n) => (n?.AsArray() ?? new JsonArray()).Select(Str).ToList();
        DisplayOffEntry Entry(JsonObject o) => new(Str(o["key"]), Str(o["name"]), Str(o["restore"]));
        List<DisplayOffRemembered> Remembered(JsonNode? n) => (n?.AsArray() ?? new JsonArray()).OfType<JsonObject>().Select(o => new DisplayOffRemembered(Str(o["key"]), "n", "r", Num(o["at"]))).ToList();
        JsonNode Keys(IEnumerable<DisplayOffRemembered> r) => new JsonArray(r.Select(x => (JsonNode)x.Key).ToArray());
        JsonNode Out(DisplayOffEntry e) => new JsonObject { ["key"] = e.Key, ["name"] = e.Name, ["restore"] = e.Restore };
        switch (fn) {
            case "problem":
                return DisplayOff.Problem(Str(i["target"]), Bool(i["builtIn"]), Strings(i["active"]), Strings(i["off"])) switch {
                    null => null, DisplayOffProblem.Unknown => "unknown", DisplayOffProblem.AlreadyOff => "alreadyOff",
                    DisplayOffProblem.BuiltIn => "builtIn", _ => "onlyScreen" };
            case "action":
                return DisplayOff.Action(Str(i["target"]), Bool(i["builtIn"]), Strings(i["active"]), Strings(i["off"])) switch {
                    TurnOffAction.TurnOff => "turnOff", TurnOffAction.SleepScreens => "sleepScreens",
                    _ => DisplayOff.Problem(Str(i["target"]), Bool(i["builtIn"]), Strings(i["active"]), Strings(i["off"])) switch {
                        DisplayOffProblem.Unknown => "unknown", DisplayOffProblem.AlreadyOff => "alreadyOff", DisplayOffProblem.BuiltIn => "builtIn", _ => "onlyScreen" } };
            case "newMain":
                return DisplayOff.NewMain((i["others"]?.AsArray() ?? new JsonArray()).OfType<JsonObject>().Select(o => new DisplayOffCandidate(Str(o["key"]), Int(o["width"]), Int(o["height"]))).ToList());
            case "rememberedStep":
                return DisplayOff.RememberedStep(Str(i["target"]), Bool(i["builtIn"]), Strings(i["active"]), Strings(i["off"])) switch {
                    RememberStep.Wait => "wait", RememberStep.TurnOff => "turnOff", _ => "drop" };
            case "rememberedIdentity":
                return DisplayOff.RememberedIdentity((string?)i["saved"], (string?)i["now"]) switch {
                    DisplayOff.RememberIdentity.Same => "same", DisplayOff.RememberIdentity.Unreadable => "unreadable", _ => "other" };
            case "stillRemembered":
                return Keys(DisplayOff.StillRemembered(Remembered(i["remembered"]), Num(i["now"]), Strings(i["skip"])));
            case "rememberAtQuit": {
                var held = Strings(i["held"]).Select(k => new DisplayOffEntry(k, "n", "r"));
                var r = DisplayOff.RememberAtQuit(Bool(i["userQuit"]), held, Remembered(i["pending"]), Num(i["now"]));
                return new JsonArray(r.Select(x => (JsonNode)new JsonObject { ["key"] = x.Key, ["at"] = x.At }).ToArray());
            }
            case "decodeRemembered": return Keys(DisplayOff.DecodeRemembered(Str(i["text"])));
            case "mustRestoreNow": return DisplayOff.MustRestoreNow(Int(i["active"]), Int(i["off"]));
            case "list": {
                var list = new DisplayOffList(); var returned = new List<string>();
                foreach (var s in (i["steps"]?.AsArray() ?? new JsonArray()).OfType<JsonObject>()) {
                    switch (Str(s["op"])) {
                        case "off": list.TurnedOff(Entry(s)); break;
                        case "on": list.TurnedOn(Str(s["key"])); break;
                        case "reconcile": returned.AddRange(list.Reconcile(Strings(s["online"])).Select(e => e.Key)); break;
                        default: throw new UnknownFunction(Str(s["op"]));
                    }
                }
                return new JsonObject { ["keys"] = new JsonArray(list.Keys.Select(k => (JsonNode)k).ToArray()), ["returned"] = new JsonArray(returned.Select(k => (JsonNode)k).ToArray()) };
            }
            case "pick": {
                int n = DisplayOff.Pick(Str(i["match"]), Strings(i["names"]));
                return n >= 0 ? n : n == -1 ? "none" : "many";
            }
            case "decode":
                return DisplayOff.Decode(Str(i["text"])) is { } l ? new JsonArray(l.Select(Out).ToArray()) : null;
            case "roundTrip": {
                var list = new DisplayOffList((i["entries"]?.AsArray() ?? new JsonArray()).OfType<JsonObject>().Select(Entry));
                var back = DisplayOff.Decode(DisplayOff.Encode(list));
                return back is null ? null : new JsonArray(back.Select(Out).ToArray());
            }
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? ConfigCases(string fn, JsonObject i) {
        if (fn != "parse") throw new UnknownFunction(fn);
        var (cfg, _, problem) = Config.Parse(Str(i["text"]));
        return new JsonObject {
            ["problem"] = problem switch { Config.Problem.Json => "json", Config.Problem.Value => "value", Config.Problem.Source => "source", _ => "none" },
            ["source"] = cfg.Effective switch { Source.Sun => "sun", Source.HomeAssistant => "homeAssistant", _ => "off" },
        };
    }

    /// A SettingsEdit from the shared cases' JSON.
    static SettingsEdit SettingsEditOf(JsonNode? json) {
        var e = json!.AsObject();
        var monitors = (e["monitors"]?.AsArray() ?? new JsonArray()).Select(x => x!.AsObject()).Select(m =>
            new SettingsEdit.Monitor(Str(m["name"]), Str(m["suggestedMatch"]), Str(m["label"]), Int(m["day"]), Int(m["blindDown"]), Int(m["night"]),
                                     Contrast: OptInt(m["contrast"]), ContrastEditable: Bool(m["contrastEditable"]),
                                     NightLights: OptInt(m["nightLights"]), NightLightsEditable: Bool(m["nightLightsEditable"]),
                                     DimBelow: OptInt(m["dimBelow"]), DimBelowEditable: Bool(m["dimBelowEditable"]),
                                     SoftwareDim: Bool(m["softwareDim"]), SoftwareDimEditable: Bool(m["softwareDimEditable"])) {
                ColorEditable = Bool(m["colorEditable"]), ColorProfile = OptStr(m["colorProfile"]), ColorProfileDark = OptStr(m["colorProfileDark"]),
                ColorPreset = OptInt(m["colorPreset"]), ColorPresetDark = OptInt(m["colorPresetDark"]), ColorByAppearance = Bool(m["colorByAppearance"]),
                Warmth = OptInt(m["warmth"]), WarmthEditable = Bool(m["warmthEditable"]), WarmthNightOnly = Bool(m["warmthNightOnly"]), WarmthNightOnlyEditable = Bool(m["warmthNightOnlyEditable"]),
            }).ToList();
        return new SettingsEdit(Str(e["source"]), OptNum(e["latitude"]), OptNum(e["longitude"]), monitors, OptStr(e["haURL"]) ?? "",
                                OptStr(e["autoSwitch"]) ?? "", OptStr(e["sun"]) ?? "", OptStr(e["cover"]) ?? "", OptStr(e["lights"]) ?? "",
                                (e["tuning"]?.AsObject() ?? new JsonObject()).ToDictionary(p => p.Key, p => Num(p.Value)), OptBool(e["themeRoom"])) { Light = OptStr(e["light"]) ?? "" };
    }

    static JsonNode? ConfigEdit(string fn, JsonObject i) {
        string? original = OptStr(i["original"]);
        static JsonNode? Saved(Func<string> make) {
            try { return JsonNode.Parse(make()); }
            catch (Exception e) when (e is InvalidDataException or JsonException) { return new JsonObject { ["error"] = true }; }
        }
        switch (fn) {
            case "setLevels":
                var levels = (i["levels"]?.AsObject() ?? new JsonObject()).ToDictionary(p => p.Key, p => Int(p.Value));
                return Saved(() => ConfigPatch.SetLevels(levels, Str(i["display"]), Str(i["suggestedMatch"]), original));
            case "setCheckUpdates":
                return Saved(() => ConfigPatch.SetCheckUpdates(Bool(i["on"]), original));
            case "setTurnOffTarget":
                return Saved(() => ConfigPatch.SetTurnOffTarget(OptStr(i["target"]), original));
            case "setSleepScreens":
                return Saved(() => ConfigPatch.SetSleepScreens(Int(i["delay"]), Bool(i["wakeOnDevices"]), original));
            case "apply": return Saved(() => ConfigPatch.Apply(SettingsEditOf(i["edit"]), original));
            case "patch":
                // The form against the form as loaded, written onto the file as it is now, after the user's answer to the conflicts.
                try {
                    var current = OptStr(i["current"]) ?? OptStr(i["baseline"]);
                    var changes = ConfigPatch.Changes(SettingsEditOf(i["loaded"]), SettingsEditOf(i["edit"]), OptStr(i["baseline"]));
                    var conflicts = ConfigPatch.Conflicts(changes, OptStr(i["baseline"]), current, Bool(i["usbDirty"]));
                    var kept = ConfigPatch.Resolve(changes, conflicts, Bool(i["keepMine"]));
                    return new JsonObject { ["saved"] = JsonNode.Parse(ConfigPatch.ApplyChanges(kept, current)), ["conflicts"] = new JsonArray(conflicts.Select(c => (JsonNode?)JsonValue.Create(c.Text)).ToArray()) };
                } catch (Exception ex) when (ex is InvalidDataException or JsonException) { return new JsonObject { ["error"] = true }; }
            case "hasComments": return ConfigPatch.HasComments(Str(i["text"]));
            case "percent": return SettingsRule.Percent(Num(i["v"]));
            case "sourceTag": return SettingsRule.SourceTag(OptStr(i["raw"]), Str(i["resolved"]));
            case "closeAction": return SettingsRule.CloseAction(Bool(i["dirty"]));
            case "diskAction": return SettingsRule.DiskAction(Bool(i["fileChanged"]), Bool(i["dirty"]), Bool(i["replacesDraft"]));
            case "problemBanner": return SettingsRule.ProblemBanner(OptStr(i["problem"]));
            case "canSave": return SettingsRule.CanSave(OptStr(i["problem"]), Bool(i["fileConflict"]));
            case "monitorGroups":
                return new JsonArray(MonitorMatch.Groups(Strs(i["names"]), Strs(i["matches"])).Select(g => (JsonNode)new JsonArray(g.Select(x => (JsonNode?)JsonValue.Create(x)).ToArray())).ToArray());
            case "cardTitle": return MonitorMatch.CardTitle(Strs(i["names"]));
            case "parseNumber": return SettingsRule.ParseNumber(Str(i["text"])) is double pn ? JsonValue.Create(pn) : null;
            case "newEntryMatches": return new JsonArray(MonitorMatch.NewEntryMatches(Strs(i["names"]), Strs(i["existing"])).Select(x => (JsonNode?)JsonValue.Create(x)).ToArray());
            case "bestMatch": return MonitorMatch.Best(Str(i["name"]), Strs(i["matches"])) is int bm ? JsonValue.Create(bm) : null;
            case "matchNotes": return new JsonArray(MonitorMatch.Notes(Strs(i["names"]), Strs(i["matches"])).Select(x => (JsonNode?)JsonValue.Create(x)).ToArray());
            case "entryKey": return MonitorMatch.EntryKey(Str(i["name"]), Strs(i["matches"]));
            default: throw new UnknownFunction(fn);
        }
    }

    sealed class FakeProfile(string? shown, bool readable, bool putOk, bool stuck, bool unreadableAfter) : IColorOs {
        public List<string?> Puts = new();
        public (bool Readable, string? Name) CurrentDefault() => (readable, shown);
        public bool? PerUserOn() => true;
        public bool SetDefault(string file) {
            Puts.Add(file);
            if (putOk && !stuck) shown = file;
            if (unreadableAfter) readable = false;
            return putOk;
        }
        public List<string>? Associated() => [];
        public bool Disassociate(string file) => true;
        public bool SetPerUser(bool on) => true;
        public int? ReadPreset() => null;
        public bool WritePreset(int value) => false;
    }

    /// The config text a save produces, for the round-trip runner (the same helpers ConfigEdit uses).
    static string ConfigEditText(string fn, JsonObject i, string? original) {
        switch (fn) {
            case "setLevels":
                var levels = (i["levels"]?.AsObject() ?? new JsonObject()).ToDictionary(p => p.Key, p => Int(p.Value));
                return ConfigPatch.SetLevels(levels, Str(i["display"]), Str(i["suggestedMatch"]), original);
            case "apply": return ConfigPatch.Apply(SettingsEditOf(i["edit"]), original);
            case "setCheckUpdates": return ConfigPatch.SetCheckUpdates(Bool(i["on"]), original);
            case "setTurnOffTarget": return ConfigPatch.SetTurnOffTarget(OptStr(i["target"]), original);
            case "setSleepScreens": return ConfigPatch.SetSleepScreens(Int(i["delay"]), Bool(i["wakeOnDevices"]), original);
            default: throw new UnknownFunction(fn);
        }
    }

    static readonly JsonSerializerOptions ConfigSnapshot = new() {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, IgnoreReadOnlyProperties = true,
        DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
    };

    static JsonNode? ConfigKeys(string fn, JsonObject i) {
        if (fn != "configKeys") throw new UnknownFunction(fn);
        var input = i["config"]!.AsObject();
        var (cfg, error, _) = Config.Parse(input.ToJsonString());
        Assert.Null(error);
        var expected = (JsonObject)input.DeepClone();
        foreach (var key in i["macOnly"]!.AsArray()) Assert.True(expected.Remove(Str(key)));
        var decoded = JsonSerializer.SerializeToNode(cfg, ConfigSnapshot);
        Assert.True(Same(expected, decoded), $"decoded config: {Show(decoded)}");
        return new JsonObject {
            ["source"] = JsonNamingPolicy.CamelCase.ConvertName(cfg.Effective.ToString()),
            ["sleepDelay"] = cfg.SleepDelay, ["wakeOnDevices"] = cfg.WakeOnDevices,
        };
    }

    static JsonNode? ConfigRoundTrip(string fn, JsonObject i) {
        string original = Str(i["original"]), old = Str(i["old"]), replacement = Str(i["new"]);
        Assert.Equal(2, original.Split(old, StringSplitOptions.None).Length);
        string expected = original.Replace(old, replacement, StringComparison.Ordinal);
        string path = Path.Combine(Path.GetTempPath(), $"daylit-config-{Guid.NewGuid()}.json");
        Config Load(string text) {
            File.WriteAllText(path, text);
            var (cfg, error) = Config.Load(path);
            Assert.Equal(text, File.ReadAllText(path));
            Assert.Null(error);
            return cfg;
        }
        static JsonNode? Object(string text) => JsonNode.Parse(text, documentOptions:
            new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
        try {
            Load(original);
            string saved = ConfigEditText(fn, i, original);
            var reloaded = Load(saved);
            var wanted = Load(expected);
            return new JsonObject {
                ["preserved"] = JsonNode.DeepEquals(Object(expected), Object(saved)),
                ["effective"] = reloaded.Effective == wanted.Effective &&
                    Same(JsonSerializer.SerializeToNode(wanted, ConfigSnapshot), JsonSerializer.SerializeToNode(reloaded, ConfigSnapshot)),
                ["stable"] = ConfigEditText(fn, i, saved) == saved,
            };
        } finally { File.Delete(path); }
    }

    static JsonNode? NumericInputs(string fn, JsonObject i) {
        switch (fn) {
            case "config": return Config.Parse(Str(i["text"])).problem == Config.Problem.None;
            case "numeric-inputs/wholeInput": return InputRule.Whole(OptNum(i["v"]));
            case "numeric-inputs/contrast": return ContrastRule.ToWrite(Num(i["v"]), true, null);
            default:
                var parts = fn.Split('/');
                if (parts.Length != 2 || parts[0] == "numeric-inputs" || !Runners.TryGetValue(parts[0] + ".json", out var run))
                    throw new UnknownFunction(fn);
                return run(parts[1], i);
        }
    }

    static JsonNode? ColorCases(string fn, JsonObject i) {
        switch (fn) {
            case "choice":
                var c = ColorRule.ChoiceFor(OptStr(i["profile"]), OptInt(i["preset"]), OptStr(i["darkProfile"]), OptInt(i["darkPreset"]), Bool(i["byAppearance"]), Bool(i["dark"]));
                return new JsonObject { ["profile"] = c.Profile, ["preset"] = c.Preset };
            case "decide":
                bool? sp = IsNull(i["seenPeriod"]) ? null : Bool(i["seenPeriod"]);
                return ColorRule.Decide(OptStr(i["target"]), OptStr(i["current"]), new ColorRule.Seen(sp, OptStr(i["seenTarget"])), Bool(i["period"])).ToString().ToLowerInvariant();
            case "timeline":
                // One display over several passes: a pass is an appearance switch, a wake, a reload or a display change.
                string? display = OptStr(i["display"]);
                var seen = new ColorRule.Seen();
                var shown = new JsonArray();
                foreach (var step in (i["steps"]?.AsArray() ?? new JsonArray()).Select(x => x!.AsObject())) {
                    if (OptStr(step["hand"]) is string hand) display = hand;
                    bool dark = Bool(step["dark"]), by = Bool(i["byAppearance"]);
                    var target = ColorRule.ChoiceFor(OptStr(i["profile"]), null, OptStr(i["darkProfile"]), null, by, dark).Profile;
                    bool period = ColorRule.Period(by, dark);
                    seen = ColorRule.SettledAfterEmpty(target, seen, period);
                    if (Bool(step["idle"])) { seen = ColorRule.EnteredStretch(seen, period); shown.Add(display); continue; }
                    switch (ColorRule.Decide(target, display, seen, period)) {
                        case ColorRule.Action.Record: seen = new ColorRule.Seen(period, target); break;
                        case ColorRule.Action.Write when !Bool(step["refuse"]): display = target; seen = new ColorRule.Seen(period, target); break;
                    }
                    shown.Add(display);
                }
                return shown;
            case "shouldRestore": return ColorRule.ShouldRestore(OptStr(i["lastWritten"]), OptStr(i["current"]));
            case "restoreStep": return ColorRule.RestoreStep(OptStr(i["lastWritten"]), OptStr(i["current"]), Bool(i["readable"])).ToString().ToLowerInvariant();
            case "restoredAs": return ColorRule.RestoredAs(OptStr(i["wanted"]), OptStr(i["readBack"]));
            case "colorRestore":
                // The production path: ColorRestorer over a fake Windows that behaves as the case says.
                var fake = new FakeProfile(OptStr(i["current"]), Bool(i["readable"]), Bool(i["putOk"]), Bool(i["stuck"]), Bool(i["unreadableAfter"]));
                var rec = new ColorUndoRecord { DefaultWas = OptStr(i["before"]), Last = OptStr(i["last"]), Pending = OptStr(i["pending"]), PendingAt = DateTime.UtcNow };
                if (i["confirmed"] is JsonArray known) foreach (var k in known) rec.ProfilesConfirmed.Add(k!.GetValue<string>());
                var r = ColorRestorer.RunKind(rec, fake);
                var put = new JsonArray(); foreach (var n in fake.Puts) put.Add(n);
                return new JsonObject { ["result"] = r.Kind switch { RestoreKind.Done => "done", RestoreKind.RetryLater => "retryLater", _ => "failed" }, ["put"] = put };
            case "profileCleared": return ColorRule.ProfileCleared(OptStr(i["profile"]), OptStr(i["darkProfile"]), Bool(i["byAppearance"]));
            case "presets": return ColorRule.PresetsFromCapabilities(Str(i["caps"])) is { } list ? new JsonArray(list.Select(n => (JsonNode)n).ToArray()) : null;
            case "presetToSend":
                int[]? listed = IsNull(i["listed"]) ? null : Nums(i["listed"]).Select(n => (int)n).ToArray();
                return ColorRule.PresetToSend(OptInt(i["value"]), listed);
            case "presetName": return ColorRule.PresetName(Int(i["v"]));
            case "isDisplayProfile": return ColorRule.IsDisplayProfile(Convert.FromHexString(Str(i["header"])));
            default: throw new UnknownFunction(fn);
        }
    }

    static JsonNode? SuggestCases(string fn, JsonObject i) {
        switch (fn) {
            case "applyClearsOffset": return Suggest.ApplyClearsOffset(OptBool(i["mainInHA"]), Bool(i["fileWritten"]));
            case "roundToStep":
                var s = i["step"]!.AsObject();
                return Suggest.RoundToStep(Num(i["v"]), new NumberStep(Num(s["min"]), Num(s["max"]), Num(s["step"])));
            case "fmt": return Suggestion.Fmt(Num(i["v"]));
            case "sameLevels": return Suggest.SameLevels(Nums(i["a"]), Nums(i["b"]));
            case "numberStep":
                return NumberStep.Parse(Str(i["json"])) is { } st ? new JsonObject { ["min"] = st.Min, ["max"] = st.Max, ["step"] = st.Step } : null;
            case "settleHolds":
                var c = i["context"]?.AsObject() ?? new JsonObject();
                var ctx = new SampleContext(Bool(c["follower"]), Bool(c["writeFailed"]), Bool(c["idle"]), Bool(c["paused"]), Bool(c["sunFallback"]));
                return Suggest.SettleHolds(Bool(i["auto"]), Bool(i["offsetHeld"]), ctx);
            case "nextChange":
                var samples = Nums(i["at"]).Select(at => new Sample("m", 50, 60, 1, 1, 20, false, new double[] { 70, 40, 20 }, at));
                return Suggest.NextChange(samples, Nums(i["dismissedUntil"]), Num(i["now"]));
            case "due": return Suggest.Due(OptNum(i["next"]), Num(i["now"]));
            default: throw new UnknownFunction(fn);
        }
    }

    static TokenDestination? Dest(JsonNode? n) => n is JsonObject o ? TokenDestination.Create(OptStr(o["url"]), OptStr(o["tokenName"])) : null;
    static JsonNode Json(TokenDestination d) => new JsonObject { ["url"] = d.Url, ["tokenName"] = d.TokenName };
    static string Decision(TokenDestinationRule.Decision d) => d switch {
        TokenDestinationRule.Decision.Send => "send", TokenDestinationRule.Decision.NoToken => "noToken",
        TokenDestinationRule.Decision.Ask => "ask", _ => "hold" };

    static JsonNode? TokenDestinationCases(string fn, JsonObject i) => fn switch {
        "normalise" => TokenDestination.Normalise(Str(i["url"])),
        "shown" => TokenDestination.Create(OptStr(i["url"]), OptStr(i["tokenName"]))!.Shown,
        "urlToApprove" => TokenDestinationRule.UrlToApprove(Str(i["typed"]), Str(i["loaded"]), OptStr(i["written"])),
        "resolveName" => TokenDestination.ResolveName(OptStr(i["tokenName"])),
        "tokenName" => TokenDestination.Create(OptStr(i["url"]), OptStr(i["tokenName"]))!.TokenName,
        "decide" => Decision(TokenDestinationRule.Decide(Dest(i["current"]), Dest(i["remembered"]), () => Bool(i["tokenStored"]))),
        "allows" => TokenDestinationRule.Allows(Enum.GetValues<TokenDestinationRule.Decision>().FirstOrDefault(d => Decision(d) == Str(i["decision"]), TokenDestinationRule.Decision.Hold)),
        "afterURLEdit" => Json(TokenDestinationRule.AfterUrlEdit(Dest(i["current"])!, Dest(i["remembered"]))),
        "testMayUseToken" => TokenDestinationRule.TestMayUseToken(Dest(i["typed"]), Dest(i["remembered"])),
        "question" => TokenDestinationRule.Question(Dest(i["current"])!, Dest(i["remembered"])),
        "heldLine" => TokenDestinationRule.HeldLine(Dest(i["current"])!, Dest(i["remembered"])),
        "showQuestion" => TokenDestinationRule.ShowQuestion(Dest(i["current"])!, Dest(i["dismissed"]), OptNum(i["dismissedAt"]), Num(i["now"])),
        _ => throw new UnknownFunction(fn),
    };

    static JsonNode? RedirectCases(string fn, JsonObject i) => fn switch {
        "isRedirect" => HaErrorRule.IsRedirect((int)Num(i["status"])),
        "statusCause" => HaErrorRule.StatusCause((int)Num(i["status"])),
        _ => throw new UnknownFunction(fn),
    };

    static JsonNode? HaCache(string fn, JsonObject i) => fn switch {
        "stale" => HaCacheRule.Stale(OptStr(i["oldURL"]), OptStr(i["newURL"]), OptStr(i["oldEntity"]), OptStr(i["newEntity"])),
        "pendingKey" => HaCacheRule.PendingKey(OptStr(i["url"]), OptStr(i["entity"])),
        "levelsKey" => HaCacheRule.LevelsKey(OptStr(i["day"]), OptStr(i["blindDown"]), OptStr(i["night"]), OptStr(i["nightLights"])),
        "levels" => HaLevelsSteps(i),
        "lights" => HaLightsSteps(i),
        "lastAuto" => HaLastAuto(i),
        "outageStale" => HaCacheRule.OutageStale(OptStr(i["oldURL"]), OptStr(i["newURL"]), Bool(i["fromHA"])),
        "resubscribed" => HaResubscribed((int)Num(i["subscriptions"])),
        "fallbackDeadline" => HaCacheRule.FallbackDeadline(OptNum(i["downSince"]), Num(i["after"]), Bool(i["hasLocation"])),
        "checkDelay" => HaCacheRule.CheckDelay(i["deadlines"]!.AsArray().Select(OptNum).ToArray(), Num(i["decidedAt"]), Num(i["now"])),
        _ => throw new UnknownFunction(fn),
    };

    static JsonNode HaLevelsSteps(JsonObject i) {
        var memory = new HaLevelMemory();
        return new JsonArray(i["steps"]!.AsArray().Select(n => (JsonNode)new JsonArray(
            memory.Apply(Nums(n!["row"]), OptStr(n["url"]), [OptStr(n["day"]), OptStr(n["blindDown"]), OptStr(n["night"]), OptStr(n["nightLights"])])
                .Select(v => (JsonNode)v).ToArray())).ToArray());
    }

    static JsonNode HaLightsSteps(JsonObject i) {
        var memory = new HaLightsMemory();
        return new JsonArray(i["steps"]!.AsArray().Select(n => {
            var s = n!.AsObject();
            string? url = OptStr(s["url"]), entity = OptStr(s["entity"]);
            double at = Num(s["at"]);
            if (Bool(s["ask"])) return (JsonNode?)memory.Held(url, entity, at);
            var r = memory.Apply(url, entity, new HaRoom(Bool(s["lights"]), Num(s["bri"]), Num(s["sat"])), Bool(s["gone"]), at);
            return new JsonObject { ["lights"] = r.Lights, ["bri"] = r.Bri, ["sat"] = r.Sat, ["expires"] = memory.Expiry(url, entity) };
        }).ToArray());
    }

    static JsonNode HaResubscribed(int count) {
        var subscriptions = new PushSubscriptions();
        return new JsonArray(Enumerable.Range(0, count).Select(_ => (JsonNode)subscriptions.Subscribed()).ToArray());
    }

    static JsonNode HaLastAuto(JsonObject i) {
        var (value, migrate) = HaCacheRule.LastAuto(OptBool(i["value"]), OptStr(i["savedKey"]), OptStr(i["url"]), OptStr(i["entity"]));
        return new JsonObject { ["value"] = value, ["migrate"] = migrate };
    }

    static JsonNode? ReadStateCases(string fn, JsonObject i) {
        var names = new Dictionary<string, ReadState> {
            ["unknown"] = ReadState.Unknown, ["readable"] = ReadState.Readable, ["writeOnly"] = ReadState.WriteOnly, ["silent"] = ReadState.Silent,
        };
        string Name(ReadState r) => names.First(kv => kv.Value == r).Key;
        var st = names.TryGetValue(Str(i["state"]), out var v) ? v : ReadState.Unknown;
        return fn switch {
            "afterRead" => Name(st.AfterRead(Bool(i["ok"]))),
            "afterUserWrite" => Name(st.AfterUserWrite(Bool(i["ok"]))),
            "current" => st.Current(OptInt(i["reading"]), (int)Num(i["slider"])),
            "usable" => st.Usable(),
            "appliedAfter" => ReadRules.AppliedAfter(Bool(i["ok"]), (int)Num(i["sent"]), OptInt(i["applied"])),
            "revertAfterUserWrite" => st.RevertAfterUserWrite(Bool(i["ok"]), OptInt(i["applied"])),
            _ => throw new UnknownFunction(fn),
        };
    }

    // MARK: JSON values

    static bool IsNull(JsonNode? n) => n is null || n.GetValueKind() == JsonValueKind.Null;
    /// A number, or one of the texts "NaN", "Infinity", "-Infinity" (JSON has no such numbers).
    static double Num(JsonNode? n) => n?.GetValueKind() switch {
        JsonValueKind.Number => Double(n),
        JsonValueKind.String => n.GetValue<string>() switch {
            "NaN" => double.NaN, "Infinity" => double.PositiveInfinity, "-Infinity" => double.NegativeInfinity,
            var s => double.Parse(s, CultureInfo.InvariantCulture) },
        _ => double.NaN,
    };
    /// A JSON number as a double, whichever CLR number it holds (one built here may hold an int or a decimal).
    static double Double(JsonNode n) {
        var v = n.AsValue();
        if (v.TryGetValue(out double d)) return d;
        if (v.TryGetValue(out int i)) return i;
        if (v.TryGetValue(out long l)) return l;
        if (v.TryGetValue(out decimal m)) return (double)m;
        return v.GetValue<double>();
    }
    static double? OptNum(JsonNode? n) => IsNull(n) ? null : Num(n);
    static string[] Strs(JsonNode? n) => (n?.AsArray() ?? new JsonArray()).Select(Str).ToArray();
    static double[] Nums(JsonNode? n) => (n?.AsArray() ?? new JsonArray()).Select(Num).ToArray();
    static int Int(JsonNode? n) => (int)Num(n);
    static int? OptInt(JsonNode? n) => IsNull(n) ? null : Int(n);
    static bool Bool(JsonNode? n) => n?.GetValueKind() == JsonValueKind.True;
    static bool? OptBool(JsonNode? n) => IsNull(n) ? null : Bool(n);
    static string Str(JsonNode? n) => OptStr(n) ?? "";
    static string? OptStr(JsonNode? n) => n?.GetValueKind() == JsonValueKind.String ? n.GetValue<string>() : null;
    static JsonArray Arr(IEnumerable<double> v) => new(v.Select(x => (JsonNode)x).ToArray());

    /// The expected JSON value and the result agree: numbers to 1e-9 (relative), lists and objects member by member.
    static bool Same(JsonNode? want, JsonNode? got) {
        if (IsNull(want) || IsNull(got)) return IsNull(want) && IsNull(got);
        var w = want!.GetValueKind(); var g = got!.GetValueKind();
        switch (w) {
            case JsonValueKind.True or JsonValueKind.False: return g == w;
            case JsonValueKind.Number:
                if (g != JsonValueKind.Number) return false;
                double a = Double(want), b = Double(got);
                return a == b || Math.Abs(a - b) <= 1e-9 * Math.Max(1, Math.Abs(a));
            case JsonValueKind.String: return g == JsonValueKind.String && want.GetValue<string>() == got.GetValue<string>();
            case JsonValueKind.Array:
                var wa = want.AsArray(); var ga = got as JsonArray;
                return ga != null && ga.Count == wa.Count && wa.Zip(ga).All(p => Same(p.First, p.Second));
            case JsonValueKind.Object:
                var wo = want.AsObject(); var go = got as JsonObject;
                return go != null && go.Count == wo.Count && wo.All(p => go.ContainsKey(p.Key) && Same(p.Value, go[p.Key]));
            default: return false;
        }
    }

    static string Show(JsonNode? n) {
        try { return n?.ToJsonString() ?? "null"; } catch (ArgumentException) { return n?.ToString() ?? "null"; }
    }
}
