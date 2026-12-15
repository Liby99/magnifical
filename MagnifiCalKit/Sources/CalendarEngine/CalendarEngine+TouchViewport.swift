import CalendarGeometry
import CoreGraphics

struct TouchColumnAnchors {
    var quarters: [CGFloat?] = [nil, nil, nil, nil]
    var month: CGFloat?
}

extension CalendarEngine {
    /// Resize the mobile calendar before mounting the replacement scroll drivers. Reproject
    /// content coordinates into the new window instead of interpreting old pixels as new
    /// offsets. The engine, selected item, zoom animation and any open editor stay alive.
    public func setTouchViewport(_ next: Viewport) {
        guard next.touch != nil, next.w > Layout.labelW, next.h > 1, next != viewport else { return }
        let old = viewport
        guard old.touch != nil else {
            setViewport(next)
            return
        }

        // A live resize can interrupt a finger swipe without delivering a final scroll phase.
        // Pick the most visible page, leaving engine-driven navigation alone.
        scroll.liveMonthScrolling = false
        scroll.liveWeekScrolling = false
        scroll.liveDayScrolling = false
        if anim.monthAnim != nil, anim.monthGlide == nil {
            focus = chrome.displayFocus
            anim.monthAnim = nil
        }
        if daily.anim != nil, anim.dayTween == nil {
            daily.dom = chrome.displayDom
            daily.anim = nil
        }
        let oldY = scrollY
        let oldTimeline = chrome.level >= 2 ? timelineInfo(snapshot()) : nil
        setViewport(next)

        // Preserve an edge when parked there. Else keep the middle month and day in view.
        if oldY <= 0 {
            scrollY = 0
        } else if oldY >= yearMaxScroll(old) - 0.5 {
            scrollY = yearMaxScroll(next)
        } else {
            scrollY = clamp(oldY + (old.h - next.h) / 2 + next.yearTop - old.yearTop,
                            0, yearMaxScroll(next))
        }
        // A wide window clamps every strip to zero. Retain each center separately so
        // shrinking it again restores the original days. A subsequent user scroll wins.
        func project(_ day: CGFloat, into vp: Viewport) -> CGFloat {
            clamp(day * yearDayW(vp) - (vp.w - Layout.labelW) / 2, 0, yearQuarterMaxX(vp))
        }
        func shift(_ x: CGFloat, anchor: inout CGFloat?) -> CGFloat {
            if let day = anchor, abs(project(day, into: old) - x) < 1 {
                return project(day, into: next)
            }
            let day: CGFloat
            if x <= 0.5 {
                day = 0
            } else if x >= yearQuarterMaxX(old) - 0.5 {
                day = 31
            } else {
                day = (x + (old.w - Layout.labelW) / 2) / yearDayW(old)
            }
            anchor = day
            return project(day, into: next)
        }
        for q in yearQX.indices {
            yearQX[q] = shift(yearQX[q], anchor: &touchColumns.quarters[q])
        }
        monthQX = shift(monthQX, anchor: &touchColumns.month)

        if chrome.level == 3 {
            week = weekFor(dom: daily.dom)
        } else if anim.weekTween == nil {
            let start = week * 7 + (old.weekDaysVisible - next.weekDaysVisible) / 2
            week = clamp(start.rounded() / 7, weekBounds.min, weekBounds.max)
        }
        if let oldTimeline {
            let timeline = timelineInfo(snapshot())
            if oldTimeline.hourH > 0, tlScroll > 0 {
                let hour = (tlScroll + oldTimeline.viewH / 2) / oldTimeline.hourH
                tlScroll = clamp(hour * timeline.hourH - timeline.viewH / 2, 0, timeline.maxScroll)
            } else {
                tlScroll = 0
            }
        }
        pushChrome(level: chrome.level)
    }
}
