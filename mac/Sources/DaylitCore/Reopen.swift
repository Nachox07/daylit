// What opening Daylit again does. No AppKit, so it is unit-tested.
import Foundation

public enum ReopenAction: Equatable {
    case showPanel, showWindow
}

/// A Dock click, Finder/Spotlight/`open -a`, or a second copy handing over: with one of Daylit's windows
/// open (the reason the icon is in the Dock) that window comes forward and the panel stays closed;
/// with none open the panel opens.
public func reopenAction(windowOpen: Bool) -> ReopenAction {
    windowOpen ? .showWindow : .showPanel
}
