import AppKit
import SwiftUI

struct FloatingSidebarOverlay: View {
    @EnvironmentObject private var sidebarManager: SidebarManager

    let containerWidth: CGFloat
    @Binding var showFloatingSidebar: Bool
    @Binding var isMouseOverSidebar: Bool
    var isResizing: Binding<Bool> = .constant(false)

    @State private var dragWidth: CGFloat?

    var body: some View {
        let totalWidth = max(containerWidth, SidebarManager.minSidebarWidth)
        let maxWidth = max(SidebarManager.minSidebarWidth, min(SidebarManager.maxSidebarWidth, totalWidth * 0.35))
        let baseWidth = sidebarManager.clampedSidebarWidth(for: totalWidth)
        let floatingWidth = min(max(SidebarManager.minSidebarWidth, dragWidth ?? baseWidth), maxWidth)

        let isPrimary = sidebarManager.sidebarPosition == .primary

        ZStack(alignment: isPrimary ? .leading : .trailing) {
            // Hover arming strip first (non-hit-testable). Sidebar chrome must
            // stay above it so settings / Space switcher remain clickable.
            // Disable animation on the tracking strip so AppKit NSTrackingArea isn't
            // torn down and rebuilt 60 times during the floating sidebar slide transition.
            HStack(spacing: 0) {
                if isPrimary {
                    hoverStrip(width: showFloatingSidebar ? floatingWidth : 10)
                    Spacer().allowsHitTesting(false)
                } else {
                    Spacer().allowsHitTesting(false)
                    hoverStrip(width: showFloatingSidebar ? floatingWidth : 10)
                }
            }
            .transaction { $0.animation = nil }
            .zIndex(0)

            let isVisible = showFloatingSidebar || dragWidth != nil
            FloatingSidebar()
                .frame(width: floatingWidth)
                .overlay(alignment: isPrimary ? .trailing : .leading) {
                    ResizeHandle(
                        dragWidth: $dragWidth,
                        sidebarManager: sidebarManager,
                        minWidth: SidebarManager.minSidebarWidth,
                        maxWidth: maxWidth
                    )
                }
                .offset(x: isVisible ? 0 : (isPrimary ? -(floatingWidth + 16) : (floatingWidth + 16)))
                .opacity(isVisible ? 1 : 0)
                .allowsHitTesting(isVisible)
                .zIndex(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(
            dragWidth == nil ? .spring(response: 0.24, dampingFraction: 0.88) : nil,
            value: showFloatingSidebar
        )
        .onChange(of: dragWidth != nil) { _, resizing in
            if isResizing.wrappedValue != resizing {
                isResizing.wrappedValue = resizing
            }
        }
        .onDisappear {
            if isResizing.wrappedValue {
                isResizing.wrappedValue = false
            }
        }
    }

    private func hoverStrip(width: CGFloat) -> some View {
        // Tracking only — never claim clicks. When the strip expands to the full
        // floating sidebar width, a hit-testable Color.clear was swallowing
        // settings / Space-switcher taps that fell through NSPageView holes.
        Color.clear
            .frame(width: width)
            .allowsHitTesting(false)
            .background(
                GlobalMouseTrackingArea(
                    mouseEntered: Binding(
                        get: { showFloatingSidebar },
                        set: { newValue in
                            isMouseOverSidebar = newValue
                            showFloatingSidebar = newValue
                        }
                    ),
                    edge: sidebarManager.sidebarPosition == .primary ? .left : .right,
                    padding: 40,
                    slack: 8
                )
            )
    }
}

private struct ResizeHandle: View {
    @Binding var dragWidth: CGFloat?
    let sidebarManager: SidebarManager
    let minWidth: CGFloat
    let maxWidth: CGFloat
    @State private var dragStartWidth: CGFloat?
    @State private var isHovering = false

    var body: some View {
        // Keep the drag strip in the vertical middle so it doesn't cover
        // header settings (top) or Space switcher / downloads (bottom).
        Rectangle()
            .fill(Color.clear)
            .frame(width: 14)
            .padding(.vertical, 48)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if isHovering {
                    isHovering = false
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let startWidth = dragStartWidth ?? CGFloat(sidebarManager.sidebarWidth)
                        if dragStartWidth == nil {
                            dragStartWidth = startWidth
                        }
                        let proposedWidth: CGFloat = if sidebarManager.sidebarPosition == .primary {
                            startWidth + value.translation.width
                        } else {
                            startWidth - value.translation.width
                        }
                        dragWidth = min(max(proposedWidth, minWidth), maxWidth)
                    }
                    .onEnded { _ in
                        if let width = dragWidth {
                            sidebarManager.setSidebarWidth(Double(width), persistImmediately: true)
                        }
                        dragStartWidth = nil
                        dragWidth = nil
                    }
            )
    }
}
