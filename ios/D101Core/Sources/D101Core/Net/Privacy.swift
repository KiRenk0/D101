import Foundation

/// 发往其他设备的日志只能由这里产生。
public enum Privacy {
    public static func sanitize(_ e: GameEvent, viewer: String) -> GameEvent {
        var copy = e
        switch e.kind {
        case .seat(var sb):
            sb.seat = sb.seat.publicFor(viewer)
            copy.kind = .seat(sb)
        case .combat(var cb):
            if let c = cb.combat {
                cb.combat = c.publicFor(viewer)
                copy.kind = .combat(cb)
            }
        case .status(var st):
            if st.seatId != viewer {
                st.set.ticked = nil
                st.set.skills = nil
                st.set.items = nil
                st.set.bag = nil
                st.set.ammo = nil
                if var r = st.set.rpg {
                    r.resources = [:]
                    st.set.rpg = r
                }
                copy.kind = .status(st)
            }
        default:
            break
        }
        return copy
    }

    public static func logForDevice(_ log: [GameEvent], viewer: String, after: Int = 0, tracker: MapFogTracker? = nil) -> [GameEvent] {
        let start = GameLog.firstAfter(log, after: after)
        var seen: [GameEvent] = []
        if start < log.count {
            seen.reserveCapacity(log.count - start)
            for i in start..<log.count {
                let e = log[i]
                if GameLog.isVisible(e, viewer: viewer) { seen.append(sanitize(e, viewer: viewer)) }
            }
        }
        if viewer == Seat.kp { return seen }
        let maps: [GameEvent]
        if let tracker {
            tracker.feed(log)
            maps = tracker.after(after)
        } else {
            maps = MapFog.party(log, after: after)
        }
        if maps.isEmpty { return seen }
        return (seen + maps).sorted { $0.seq < $1.seq }
    }
}
