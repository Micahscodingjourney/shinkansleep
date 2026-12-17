//
//  WatchConnectivityClient.swift
//  ShinkansleepWatch
//
//  The watch side of WatchConnectivity. Receives the phone's application context (plans,
//  statuses, decisions, livery, wrist wake window) and sends actions back:
//  - "I'm up": a message when the phone is reachable (it may be ringing right now),
//    otherwise queued with transferUserInfo;
//  - "On the platform" and the wrist session log: always transferUserInfo (guaranteed,
//    delivered in order even if the phone app is not running).
//

import Foundation
import WatchConnectivity

@MainActor
final class WatchConnectivityClient: NSObject {
    static let shared = WatchConnectivityClient()

    private var activated = false

    func activate() {
        guard !activated, WCSession.isSupported() else { return }
        activated = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func send(_ action: WatchAction) {
        activate()
        guard let data = action.encoded() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let payload: [String: Any] = [WatchContext.payloadKey: data]
        if action.kind == .imUp, session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        } else {
            session.transferUserInfo(payload)
        }
    }

    fileprivate func received(_ data: Data) {
        WatchStore.shared.apply(data)
    }
}

extension WatchConnectivityClient: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        guard let data = session.receivedApplicationContext[WatchContext.payloadKey] as? Data else { return }
        Task { @MainActor in
            self.received(data)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[WatchContext.payloadKey] as? Data else { return }
        Task { @MainActor in
            self.received(data)
        }
    }

    // Wave 1 (nap): the phone's train-nap cue (a wrist tap before the nap alarm).
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = WatchNapAlarm.cueData(in: userInfo) else { return }
        Task { @MainActor in WatchNapAlarm.apply(data) }
    }
}
