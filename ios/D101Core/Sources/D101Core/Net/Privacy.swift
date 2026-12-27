import Foundation

/// 发往其他设备的日志只能由这里产生。
public enum Privacy {
    public static func logForDevice(_ log: [GameEvent], viewer: String, after: Int = 0) -> [GameEvent] {
        GameLog.visible(log, viewer: viewer)
            .filter { $0.seq > after }
            .map { e in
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
    }
}
