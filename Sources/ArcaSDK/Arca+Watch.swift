import Foundation

private func hasInlineStructuralExchangeState(_ state: ExchangeState?) -> Bool {
    state?.pendingIntents != nil
}

extension Arca {

    /// Watch real-time operation events under a path prefix.
    /// Creates a path-scoped watch; the server sends initial operations in the
    /// snapshot, then streams `operation.created` / `operation.updated`.
    /// Reconnections are handled automatically. Call `stop()` when done.
    ///
    /// - Parameter path: Arca path prefix to watch (default: "/" for all operations)
    public func watchOperations(path: String = "/") async throws -> OperationWatchStream {
        await ws.ensureConnected()

        let state = SendableBox<WatchStreamState>(.loading)
        let box = SendableBox<[Operation]>([])

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected && state.value != .loading {
                    state.update { $0 = .reconnecting }
                }
            }
        }

        let gapId = await ws.onGap { [weak self] _ in
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    let resp = path != "/"
                        ? try await self.listOperations(path: path)
                        : try await self.listOperations()
                    box.update { $0 = resp.operations }
                } catch {
                    self.log.warning("watch",
                                     "operations gap recovery refetch failed",
                                     error: error,
                                     metadata: ["path": path])
                }
            }
        }

        await ws.watchPath(path)

        do {
            let resp = path != "/"
                ? try await self.listOperations(path: path)
                : try await self.listOperations()
            box.update { $0 = resp.operations }
        } catch {
            self.log.warning("watch",
                             "operations initial snapshot failed",
                             error: error,
                             metadata: ["path": path])
        }
        state.update { $0 = .connected }

        let opCallbacks = SendableBox<[UUID: @Sendable (Operation, RealmEvent) -> Void]>([:])

        let operationUpdates = await ws.operationEvents()
        let updates = AsyncStream<(Operation, RealmEvent)> { continuation in
            let task = Task {
                for await (op, event) in operationUpdates {
                    box.update { ops in
                        if let idx = ops.firstIndex(where: { $0.id == op.id }) {
                            ops[idx] = op
                        } else {
                            ops.insert(op, at: 0)
                        }
                    }
                    continuation.yield((op, event))
                    let cbs = opCallbacks.value
                    for cb in cbs.values { cb(op, event) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        let stream = OperationWatchStream(
            state: state,
            operations: box,
            updates: updates,
            stop: { [ws] in
                statusTask.cancel()
                await ws.removeGapHandler(gapId)
                await ws.unwatchPath(path)
            },
            updateCallbacks: opCallbacks
        )
        await stream.ready()
        return stream
    }

    /// Watch real-time balance updates under a path prefix.
    /// Creates a path-scoped watch; the server sends initial balances
    /// (four-bucket summary) in the snapshot, then streams `balance.updated`.
    /// Reconnections are handled automatically. Call `stop()` when done.
    ///
    /// - Parameter path: Arca path prefix to watch (default: "/" for all balances)
    public func watchBalances(path: String = "/") async throws -> BalanceWatchStream {
        await ws.ensureConnected()

        let state = SendableBox<WatchStreamState>(.loading)
        let box = SendableBox<[String: BalanceSnapshot]>([:])

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected && state.value != .loading {
                    state.update { $0 = .reconnecting }
                }
            }
        }

        let gapId = await ws.onGap { [weak self] _ in
            Task { [weak self] in
                guard let self = self else { return }
                let entities = box.value
                for (entityId, snap) in entities {
                    do {
                        let bals = try await self.getBalances(objectId: entityId)
                        box.update { $0[entityId] = BalanceSnapshot(entityId: entityId, entityPath: snap.entityPath, balances: bals) }
                    } catch {
                        self.log.warning("watch",
                                         "balances gap recovery refetch failed",
                                         error: error,
                                         metadata: ["entityId": entityId])
                    }
                }
            }
        }

        await ws.watchPath(path)

        do {
            let objects = try await self.listObjects(path: path == "/" ? nil : path)
            for obj in objects.objects {
                do {
                    let bals = try await self.getBalances(objectId: obj.id.rawValue)
                    if !bals.isEmpty {
                        box.update { $0[obj.id.rawValue] = BalanceSnapshot(entityId: obj.id.rawValue, entityPath: obj.path, balances: bals) }
                    }
                } catch {
                    self.log.warning("watch",
                                     "balances initial snapshot failed for object",
                                     error: error,
                                     metadata: ["entityId": obj.id.rawValue, "path": obj.path])
                }
            }
        } catch {
            self.log.warning("watch",
                             "balances initial listObjects failed",
                             error: error,
                             metadata: ["path": path])
        }
        state.update { $0 = .connected }

        let balCallbacks = SendableBox<[UUID: @Sendable (String, RealmEvent) -> Void]>([:])

        let balanceUpdates = await ws.balanceEvents()

        let updates = AsyncStream<(String, RealmEvent)> { continuation in
            let task = Task {
                for await (entityId, event) in balanceUpdates {
                    if path != "/", let eventPath = event.entityPath, !eventPath.hasPrefix(path) {
                        continue
                    }
                    continuation.yield((entityId, event))
                    let cbs = balCallbacks.value
                    for cb in cbs.values { cb(entityId, event) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        let stream = BalanceWatchStream(
            state: state,
            balances: box,
            updates: updates,
            stop: { [ws] in
                statusTask.cancel()
                await ws.removeGapHandler(gapId)
                await ws.unwatchPath(path)
            },
            updateCallbacks: balCallbacks
        )
        await stream.ready()
        return stream
    }

    /// Watch real-time valuation updates for a single Arca object.
    /// Creates a path-scoped watch with an aggregation watch for valuation;
    /// the server sends initial valuation in the snapshot, then streams
    /// `object.valuation` events on structural changes (fills, balance updates).
    /// Mid-price revaluation is performed client-side so valuations update in
    /// real time without consuming server bandwidth on every tick.
    /// Call `stop()` when done.
    ///
    /// The `updates` stream is buffered to the latest snapshot only: slow
    /// consumers will drop intermediate revaluations rather than accumulating
    /// them in memory.
    ///
    /// - Parameter path: Path of the Arca object to watch
    /// - Parameter exchange: Exchange identifier for mid prices (default: `"sim"`)
    public func watchObject(path: String, exchange: String = "sim") async throws -> ObjectWatchStream {
        await ws.ensureConnected()

        let state = SendableBox<WatchStreamState>(.loading)
        let valBox = SendableBox<ObjectValuation?>(nil)
        let watchIdBox = SendableBox<String?>(nil)
        let midsBox = SendableBox<[String: String]>([:])
        let retryAttemptBox = SendableBox<Int>(0)
        let retryTaskBox = SendableBox<Task<Void, Never>?>(nil)
        let continuationBox = SendableBox<AsyncStream<ObjectValuation>.Continuation?>(nil)
        let stoppedBox = SendableBox<Bool>(false)

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected && state.value != .loading {
                    state.update { $0 = .reconnecting }
                    retryTaskBox.value?.cancel()
                    retryTaskBox.update { $0 = nil }
                    retryAttemptBox.update { $0 = 0 }
                } else if s == .connected && watchIdBox.value != nil {
                    state.update { $0 = .connected }
                }
            }
        }

        let gapId = await ws.onGap { [weak self] _ in
            Task { [weak self] in
                guard let self = self, !stoppedBox.value else { return }
                let val: ObjectValuation
                do {
                    val = try await self.getObjectValuation(path: path)
                } catch {
                    self.log.warning("watch",
                                     "object valuation gap recovery refetch failed",
                                     error: error,
                                     metadata: ["path": path])
                    return
                }
                guard !stoppedBox.value else { return }
                let currentMids = midsBox.value
                let revalued = currentMids.isEmpty ? val : val.revalued(with: currentMids)
                valBox.update { $0 = revalued }
                continuationBox.value?.yield(revalued)
            }
        }

        // The object's mids interest is the markets its positions hold,
        // refreshed on every server valuation; a cash-only object asks for
        // no prices at all.
        let priceInterest = await ws.registerPriceMarkets()
        let interestRevision = SendableBox<UInt64>(0)
        let syncInterest: @Sendable (ObjectValuation) -> Void = { [ws] valuation in
            let markets = Set((valuation.positions ?? []).map(\.market))
            let revision = interestRevision.updateAndGet { $0 += 1 }
            Task { await ws.updatePriceMarkets(priceInterest, markets: markets, revision: revision) }
        }
        await ws.acquireMids(exchange: exchange, allMarkets: false)

        let objCallbacks = SendableBox<[UUID: @Sendable (ObjectValuation) -> Void]>([:])

        let yieldValuation: @Sendable (AsyncStream<ObjectValuation>.Continuation, ObjectValuation) -> Void = { cont, val in
            cont.yield(val)
            let cbs = objCallbacks.value
            for cb in cbs.values { cb(val) }
        }

        let valEvents = await ws.objectValuationEvents()
        let midsStream = await ws.midsEvents()

        let updates = AsyncStream(ObjectValuation.self, bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuationBox.update { $0 = continuation }

            let valTask = Task {
                for await (valuation, eventPath, wid, rawEvent) in valEvents {
                    guard eventPath == path else { continue }
                    watchIdBox.update { $0 = wid }

                    if rawEvent.driftCorrected == true {
                        self.log.warning("watch",
                                         "valuation drift corrected; previous value was stale",
                                         metadata: ["path": eventPath, "watchId": wid])
                    }

                    syncInterest(valuation)
                    let currentMids = midsBox.value
                    let revalued = currentMids.isEmpty ? valuation : valuation.revalued(with: currentMids)
                    valBox.update { $0 = revalued }
                    state.update { $0 = .connected }
                    yieldValuation(continuation, revalued)
                }
                continuation.finish()
            }

            let midsTask = Task {
                for await mids in midsStream {
                    midsBox.update { current in
                        for (key, value) in mids { current[key] = value }
                    }
                    guard let base = valBox.value else { continue }
                    let revalued = base.revalued(with: midsBox.value)
                    valBox.update { $0 = revalued }
                    yieldValuation(continuation, revalued)
                }
            }

            continuation.onTermination = { _ in
                valTask.cancel()
                midsTask.cancel()
            }
        }

        await ws.watchPath(path)

        return ObjectWatchStream(
            state: state,
            path: path,
            watchId: watchIdBox,
            valuation: valBox,
            updates: updates,
            stop: { [ws] in
                stoppedBox.update { $0 = true }
                continuationBox.update { $0 = nil }
                statusTask.cancel()
                await ws.removeGapHandler(gapId)
                await ws.releasePriceMarkets(priceInterest)
                await ws.releaseMids(allMarkets: false)
                await ws.unwatchPath(path)
            },
            updateCallbacks: objCallbacks
        )
    }

    /// Watch real-time valuations for multiple Arca objects.
    /// Creates one ``ObjectWatchStream`` per path and merges updates into a
    /// dictionary keyed by object path. Duplicate paths are ignored (first wins).
    /// Call `stop()` when done.
    ///
    /// The `updates` stream is buffered to the latest snapshot only: slow
    /// consumers will drop intermediate revaluations rather than accumulating
    /// them in memory.
    ///
    /// - Parameters:
    ///   - paths: Arca object paths to watch
    ///   - exchange: Exchange identifier for mid prices (default: `"sim"`)
    public func watchObjects(paths: [String], exchange: String = "sim") async throws -> ObjectsWatchStream {
        var seen = Set<String>()
        let uniquePaths = paths.filter { seen.insert($0).inserted }

        if uniquePaths.isEmpty {
            let streamState = SendableBox<WatchStreamState>(.connected)
            let valuations = SendableBox<[String: ObjectValuation]>([:])
            let mergedCallbacks = SendableBox<[UUID: @Sendable ([String: ObjectValuation]) -> Void]>([:])
            let updates = AsyncStream<[String: ObjectValuation]> { continuation in
                continuation.yield([:])
                continuation.finish()
            }
            return ObjectsWatchStream(
                state: streamState,
                valuations: valuations,
                childStreams: [],
                updates: updates,
                stop: {},
                updateCallbacks: mergedCallbacks
            )
        }

        var builtStreams: [ObjectWatchStream] = []
        builtStreams.reserveCapacity(uniquePaths.count)
        for path in uniquePaths {
            builtStreams.append(try await watchObject(path: path, exchange: exchange))
        }
        let childStreams = builtStreams

        let streamState = SendableBox<WatchStreamState>(.loading)
        let valuations = SendableBox<[String: ObjectValuation]>([:])
        let continuationBox = SendableBox<AsyncStream<[String: ObjectValuation]>.Continuation?>(nil)
        let mergedCallbacks = SendableBox<[UUID: @Sendable ([String: ObjectValuation]) -> Void]>([:])
        let stoppedBox = SendableBox<Bool>(false)

        let refreshMergedState: @Sendable () -> Void = {
            let states = childStreams.map { $0.state.value }
            if states.contains(.reconnecting) {
                streamState.update { $0 = .reconnecting }
            } else if states.contains(.loading) {
                streamState.update { $0 = .loading }
            } else {
                streamState.update { $0 = .connected }
            }
        }

        let emit: @Sendable () -> Void = {
            refreshMergedState()
            let snap = valuations.value
            continuationBox.value?.yield(snap)
            let cbs = mergedCallbacks.value
            for cb in cbs.values { cb(snap) }
        }

        let unsubsBox = SendableBox<[@Sendable () -> Void]>([])

        let updates = AsyncStream([String: ObjectValuation].self, bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuationBox.update { $0 = continuation }

            var tempUnsubs: [@Sendable () -> Void] = []
            for stream in childStreams {
                let path = stream.path
                if let v = stream.valuation.value {
                    valuations.update { $0[path] = v }
                }
                let u1 = stream.onUpdate { val in
                    valuations.update { $0[path] = val }
                    emit()
                }
                let stateBox = stream.state
                let u2 = stateBox.onChange { _ in
                    refreshMergedState()
                }
                tempUnsubs.append(u1)
                tempUnsubs.append { stateBox.removeObserver(u2) }
            }
            unsubsBox.update { $0 = tempUnsubs }
            emit()

            continuation.onTermination = { _ in
                var shouldStop = false
                stoppedBox.update {
                    if !$0 {
                        $0 = true
                        shouldStop = true
                    }
                }
                guard shouldStop else { return }
                continuationBox.update { $0 = nil }
                let unsubs = unsubsBox.value
                for u in unsubs { u() }
                unsubsBox.update { $0.removeAll() }
                for s in childStreams {
                    Task { await s.stop() }
                }
            }
        }

        let stopMerged: @Sendable () async -> Void = {
            var shouldStop = false
            stoppedBox.update {
                if !$0 {
                    $0 = true
                    shouldStop = true
                }
            }
            guard shouldStop else { return }
            continuationBox.update { $0 = nil }
            let unsubs = unsubsBox.value
            for u in unsubs { u() }
            unsubsBox.update { $0.removeAll() }
            for s in childStreams {
                await s.stop()
            }
        }

        return ObjectsWatchStream(
            state: streamState,
            valuations: valuations,
            childStreams: childStreams,
            updates: updates,
            stop: stopMerged,
            updateCallbacks: mergedCallbacks
        )
    }

    /// Watch real-time aggregation updates for a set of sources.
    /// Creates a standalone aggregation watch (not path-scoped); handles
    /// structural change events and client-side revaluation from mid prices.
    /// Call `stop()` when done.
    ///
    /// The `updates` stream is buffered to the latest snapshot only: slow
    /// consumers will drop intermediate revaluations rather than accumulating
    /// them in memory.
    ///
    /// - Parameters:
    ///   - sources: Aggregation sources to track
    ///   - exchange: Exchange identifier for mid prices (default: `"sim"`)
    public func watchAggregation(sources: [AggregationSource], exchange: String = "sim", flowsSince: String? = nil) async throws -> AggregationWatchStream {
        await ws.ensureConnected()

        // Created on the socket rather than over REST: the watch registry is
        // per pod, so a REST-created watch is silent whenever the REST call
        // and the socket land on different pods.
        let watchResponse = try await ws.createAggregationWatch(sources: sources, flowsSince: flowsSince)
        let initialAgg = watchResponse.aggregation

        let state = SendableBox<WatchStreamState>(.loading)
        let aggBox = SendableBox<PathAggregation?>(initialAgg)
        let structuralBox = SendableBox<PathAggregation?>(initialAgg)
        let midsBox = SendableBox<[String: String]>([:])
        let widBox = SendableBox<String>(watchResponse.watchId.rawValue)
        let continuationBox = SendableBox<AsyncStream<PathAggregation>.Continuation?>(nil)
        let refreshingBox = SendableBox<Bool>(false)
        let recreatePendingBox = SendableBox<Bool>(false)
        // Set while the socket the watch lives on is gone and its replacement
        // has not authenticated yet; that authentication requests the re-create.
        let socketLostBox = SendableBox<Bool>(false)
        let stoppedBox = SendableBox<Bool>(false)

        // The server destroys the watch with the connection it was created on,
        // so whenever that connection is replaced the watch is re-created on
        // the new one. A replacement that lands while a re-create is in flight
        // queues another, so the watch always ends up on the current socket; a
        // failed re-create retries with backoff.
        // Clear the flag, returning whether it was set.
        let take: @Sendable (SendableBox<Bool>) -> Bool = { box in
            var was = false
            box.update { was = $0; $0 = false }
            return was
        }
        // Set the flag, returning whether this call set it.
        let claim: @Sendable (SendableBox<Bool>) -> Bool = { box in
            var claimed = false
            box.update { if !$0 { $0 = true; claimed = true } }
            return claimed
        }
        let recreateLoop: @Sendable () async -> Void = { [weak self, ws] in
            var failures = 0
            while let self, !stoppedBox.value, take(recreatePendingBox) {
                do {
                    let oldWatchId = widBox.value
                    let newWatch = try await ws.createAggregationWatch(sources: sources, flowsSince: flowsSince)
                    guard !stoppedBox.value else {
                        await ws.destroyAggregationWatch(watchId: newWatch.watchId.rawValue)
                        break
                    }
                    widBox.update { $0 = newWatch.watchId.rawValue }
                    await ws.destroyAggregationWatch(watchId: oldWatchId)
                    structuralBox.update { $0 = newWatch.aggregation }
                    let currentMids = midsBox.value
                    let revalued = currentMids.isEmpty ? newWatch.aggregation : newWatch.aggregation.revalued(with: currentMids)
                    aggBox.update { $0 = revalued }
                    continuationBox.value?.yield(revalued)
                    if !socketLostBox.value { state.update { $0 = .connected } }
                    failures = 0
                } catch {
                    failures += 1
                    self.log.warning("watch", "aggregation watch re-create failed; retrying",
                                     error: error, metadata: ["attempt": String(failures)])
                    let backoffMs = min(UInt64(1_000) << UInt64(min(failures - 1, 5)), 30_000)
                    try? await Task.sleep(nanoseconds: backoffMs * 1_000_000)
                    recreatePendingBox.update { $0 = true }
                }
            }
        }
        let requestRecreate: @Sendable () -> Void = {
            guard !stoppedBox.value else { return }
            recreatePendingBox.update { $0 = true }
            guard claim(refreshingBox) else { return }
            Task {
                while true {
                    await recreateLoop()
                    refreshingBox.update { $0 = false }
                    // A request that landed after the loop's last check found
                    // it still running and left the work to it.
                    guard recreatePendingBox.value, !stoppedBox.value, claim(refreshingBox) else { return }
                }
            }
        }

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                switch s {
                case .disconnected, .connecting:
                    socketLostBox.update { $0 = true }
                    if state.value != .loading { state.update { $0 = .reconnecting } }
                case .connected:
                    if take(socketLostBox) { requestRecreate() }
                }
            }
        }

        // A rotation swaps the socket without an outage, so no status change
        // fires and the branch above never runs — but the watch still died with
        // the connection that retired, so without this the stream goes quiet
        // with no error. The state deliberately stays `.connected`: nothing was
        // missed, so surfacing a reconnecting spinner would be a lie.
        let rotatedStream = await ws.rotatedStream
        let rotatedTask = Task {
            for await _ in rotatedStream {
                requestRecreate()
            }
        }

        // The aggregate's mids interest is the set of market-priced rows in
        // its breakdown (the keys `revalued(with:)` looks up), refreshed on
        // every server aggregate.
        let priceInterest = await ws.registerPriceMarkets()
        let interestRevision = SendableBox<UInt64>(0)
        let syncInterest: @Sendable (PathAggregation) -> Void = { [ws] agg in
            let markets = Set(agg.breakdown.map(\.asset).filter(isCanonicalMarketId))
            let revision = interestRevision.updateAndGet { $0 += 1 }
            Task { await ws.updatePriceMarkets(priceInterest, markets: markets, revision: revision) }
        }
        if let initial = structuralBox.value { syncInterest(initial) }
        await ws.acquireMids(exchange: exchange, allMarkets: false)

        let aggCallbacks = SendableBox<[UUID: @Sendable (PathAggregation) -> Void]>([:])

        let yieldAgg: @Sendable (AsyncStream<PathAggregation>.Continuation, PathAggregation) -> Void = { cont, agg in
            cont.yield(agg)
            let cbs = aggCallbacks.value
            for cb in cbs.values { cb(agg) }
        }

        let aggEvents = await ws.aggregationEvents()
        let midsStream = await ws.midsEvents()

        let updates = AsyncStream(PathAggregation.self, bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuationBox.update { $0 = continuation }

            let aggTask = Task {
                for await (eventWatchId, agg, _) in aggEvents {
                    guard eventWatchId == widBox.value, let agg = agg else { continue }
                    structuralBox.update { $0 = agg }
                    syncInterest(agg)
                    let currentMids = midsBox.value
                    let revalued = currentMids.isEmpty ? agg : agg.revalued(with: currentMids)
                    aggBox.update { $0 = revalued }
                    state.update { $0 = .connected }
                    yieldAgg(continuation, revalued)
                }
                continuation.finish()
            }

            let midsTask = Task {
                for await mids in midsStream {
                    midsBox.update { current in
                        for (key, value) in mids { current[key] = value }
                    }
                    guard let base = structuralBox.value else { continue }
                    let revalued = base.revalued(with: midsBox.value)
                    aggBox.update { $0 = revalued }
                    yieldAgg(continuation, revalued)
                }
            }

            continuation.onTermination = { _ in
                aggTask.cancel()
                midsTask.cancel()
            }
        }

        state.update { $0 = .connected }

        let stream = AggregationWatchStream(
            state: state,
            watchId: widBox.value,
            aggregation: aggBox,
            updates: updates,
            stop: { [ws] in
                stoppedBox.update { $0 = true }
                continuationBox.update { $0 = nil }
                statusTask.cancel()
                rotatedTask.cancel()
                await ws.releasePriceMarkets(priceInterest)
                await ws.releaseMids(allMarkets: false)
                await ws.destroyAggregationWatch(watchId: widBox.value)
            },
            updateCallbacks: aggCallbacks
        )

        return stream
    }

    /// Watch real-time exchange state for an Arca exchange object.
    /// Resolves the object path from `objectId`, creates a path-scoped watch,
    /// then fetches initial state via REST and re-fetches on each `exchange.updated`
    /// event matching the object. Reconnections are handled automatically.
    /// Call `stop()` when done.
    ///
    /// Loss handling: a delivery gap or server resync marker, a reconnect, and
    /// an invalidated observation (`exchangeStateUnavailable` / an expired
    /// `validUntil`) each trigger a bounded REST re-read guarded by the
    /// observation epoch, so an older read can never overwrite a newer push.
    /// An invalidated observation is re-read on a backoff (1s doubling to a
    /// 30s ceiling) until a state is restored: `exchange.updated` has no
    /// durable log and the server drops an enrichment that exceeds its budget
    /// without a `deliverySeq`, so the next push is not guaranteed to arrive.
    ///
    /// The `updates` stream is buffered to the latest snapshot only: slow
    /// consumers will drop intermediate revaluations rather than accumulating
    /// them in memory.
    ///
    /// - Parameter objectId: Exchange Arca object ID
    public func watchExchangeState(objectId: String, exchange: String = "sim") async throws -> ExchangeStateWatchStream {
        await ws.ensureConnected()

        let detail = try await getObjectDetail(objectId: objectId)
        let objectPath = detail.object.path
        let priceInterest = await ws.registerPriceMarkets()

        let streamState = SendableBox<WatchStreamState>(.loading)
        let stateBox = SendableBox<ExchangeState?>(nil)
        let visible = positionView(objectId: objectId)
        let structuralBox = SendableBox<ExchangeState?>(nil)
        let midsBox = SendableBox<[String: String]>([:])
        // Market metadata for an ATLAS account's liquidation estimates, loaded
        // once when the first ATLAS state is seen.
        let marketsBox = SendableBox<[String: Market]?>(nil)
        let estimates: @Sendable (ExchangeState, [String: String]) -> ExchangeState = { state, mids in
            guard state.stateSource == "atlas_records", let markets = marketsBox.value else { return state }
            return state.withLiquidationEstimates(markets: markets, mids: mids)
        }
        let observationEpoch = SendableBox<UInt64>(0)
        let expiryTask = SendableBox<Task<Void, Never>?>(nil)
        let recoveryTask = SendableBox<Task<Void, Never>?>(nil)
        let recoveryAttempt = SendableBox<Int>(0)
        let stopped = SendableBox<Bool>(false)
        let continuationBox = SendableBox<AsyncStream<ExchangeState>.Continuation?>(nil)
        // scheduleRecovery and refetch refer to each other; the box breaks the cycle.
        let scheduleRecoveryBox = SendableBox<(@Sendable () -> Void)?>(nil)

        let clearRecovery: @Sendable () -> Void = {
            recoveryTask.update { $0?.cancel(); $0 = nil }
            recoveryAttempt.update { $0 = 0 }
        }
        /// Drop the current observation and arm the fallback re-read.
        /// Callers hold the epoch lock; nothing here re-enters it.
        let invalidate: @Sendable () -> Void = {
            expiryTask.update { $0?.cancel(); $0 = nil }
            visible.invalidate()
            structuralBox.update { $0 = nil }; stateBox.update { $0 = nil }
            streamState.update { $0 = .reconnecting }
            scheduleRecoveryBox.value?()
        }
        let armExpiry: @Sendable (ExchangeState, UInt64) -> Bool = { state, epoch in
            expiryTask.update { $0?.cancel(); $0 = nil }
            guard let delay = state.tradingAllocation?.remainingValidity() else { return true }
            guard delay > 0 else { invalidate(); return false }
            expiryTask.update { task in
                task = Task {
                    do { try await Task.sleep(nanoseconds: UInt64(min(delay, 86_400) * 1_000_000_000)) }
                    catch { return }
                    observationEpoch.update { current in
                        guard current == epoch, !Task.isCancelled else { return }
                        current &+= 1
                        invalidate()
                    }
                }
            }
            return true
        }
        /// Apply a structural state observed at `epoch`, unless a newer
        /// observation has landed since. The single write path for pushes,
        /// re-reads and the periodic refresh.
        let apply: @Sendable (ExchangeState, UInt64) -> Void = { structural, epoch in
            observationEpoch.update { current in
                guard !stopped.value, current == epoch else { return }
                // The epoch orders this read against pushes that arrived
                // while it was in flight; the read time orders it against
                // the state already applied. A frame the platform read
                // before that state describes an older ledger — a pre-fill
                // snapshot resolving late — and must not replace it.
                if let last = structuralBox.value, structural.observedBefore(last) {
                    self.log.debug("watch", "dropped an exchange state observed before the one applied",
                                   metadata: ["objectId": objectId, "observedAt": structural.observedAt ?? "",
                                              "appliedAt": last.observedAt ?? ""])
                    return
                }
                current &+= 1
                guard armExpiry(structural, current) else { return }
                clearRecovery()
                structuralBox.update { $0 = structural }
                let revision = current
                Task { await self.ws.updatePriceMarkets(priceInterest, markets: Set(structural.positions.map(\.market)), revision: revision) }
                let currentMids = midsBox.value
                let revalued = estimates(currentMids.isEmpty ? structural : structural.revalued(with: currentMids), currentMids)
                stateBox.update { $0 = revalued }
                visible.observe(revalued)
                streamState.update { $0 = .connected }
                continuationBox.value?.yield(revalued)
            }
        }
        /// Coalesced REST re-read. A request while one is in flight runs once
        /// more after it lands — the in-flight read belongs to an older epoch
        /// and would otherwise be the only read of that burst.
        struct RefetchGate { var inFlight = false; var queued = false }
        let gate = SendableBox(RefetchGate())
        let refetch: @Sendable () async -> Void = { [weak self] in
            var run = false
            gate.update { g in
                if g.inFlight { g.queued = true } else { g.inFlight = true; run = true }
            }
            guard run else { return }
            while true {
                if stopped.value { break }
                let epoch = observationEpoch.value
                if let self {
                    do {
                        let fresh = try await self.getExchangeState(objectId: objectId)
                        if !stopped.value { apply(fresh, epoch) }
                    } catch {
                        self.log.warning("watch", "exchange state refetch failed",
                                         error: error, metadata: ["objectId": objectId])
                    }
                }
                var again = false
                gate.update { g in
                    if g.queued && !stopped.value { g.queued = false; again = true } else { g.inFlight = false }
                }
                if !again { break }
            }
        }
        let scheduleRecovery: @Sendable () -> Void = {
            guard !stopped.value else { return }
            recoveryTask.update { $0?.cancel(); $0 = nil }
            let attempt = recoveryAttempt.value
            let base = min(30.0, pow(2.0, Double(attempt)))
            let delay = max(0, base + base * 0.2 * Double.random(in: -1...1))
            recoveryAttempt.update { $0 = min($0 + 1, 10) }
            recoveryTask.update { task in
                task = Task {
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                    guard !Task.isCancelled, !stopped.value, structuralBox.value == nil else { return }
                    await refetch()
                    guard !Task.isCancelled, !stopped.value, structuralBox.value == nil else { return }
                    scheduleRecoveryBox.value?()
                }
            }
        }
        scheduleRecoveryBox.update { $0 = scheduleRecovery }

        let initialState: ExchangeState
        do { initialState = try await getExchangeState(objectId: objectId) }
        catch { await ws.releasePriceMarkets(priceInterest); throw error }
        await ws.updatePriceMarkets(priceInterest, markets: Set(initialState.positions.map(\.market)))
        if armExpiry(initialState, 0) {
            structuralBox.update { $0 = initialState }
            stateBox.update { $0 = initialState }
            visible.observe(initialState)
            streamState.update { $0 = .connected }
        }
        if initialState.stateSource == "atlas_records" {
            // The tiers for an ATLAS account's liquidation estimates; the
            // current state is re-emitted with them once they arrive.
            Task { [weak self] in
                guard let self, let meta = try? await self.getMarketMeta() else { return }
                marketsBox.update { $0 = Dictionary(meta.universe.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }) }
                observationEpoch.update { _ in
                    guard !stopped.value, let base = structuralBox.value else { return }
                    let mids = midsBox.value
                    let next = estimates(mids.isEmpty ? base : base.revalued(with: mids), mids)
                    stateBox.update { $0 = next }
                    visible.observe(next)
                    continuationBox.value?.yield(next)
                }
            }
        }

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected && streamState.value != .loading {
                    visible.invalidate()
                    streamState.update { $0 = .reconnecting }
                } else if s == .connected && streamState.value == .reconnecting {
                    await refetch()
                }
            }
        }
        // A hole in the server-assigned deliverySeq, or a server resync
        // marker, means at least one frame for this connection was lost, and
        // there is no durable log to replay `exchange.updated` from.
        let gapId = await ws.onGap { _ in visible.invalidate(); Task { await refetch() } }
        let refresherId = registerExchangeStateRefresher(objectId: objectId) { Task { await refetch() } }

        await ws.acquireMids(exchange: exchange, allMarkets: false)
        await ws.watchPath(objectPath)

        let exchangeStream = await ws.exchangeNotifications()
        let midsStream = await ws.midsEvents()
        let fillObserverId = await ws.observePositionFills { fill, event in
            guard event.entityId == objectId || event.entityPath == objectPath else { return }
            visible.observeFill(market: fill.market, operationId: fill.orderOperationId, orderId: fill.orderId, recordedAt: fill.createdAt)
        }

        let stopUpdates = SendableBox<(@Sendable () -> Void)?>(nil)
        let updates = AsyncStream(ExchangeState.self, bufferingPolicy: .bufferingNewest(1)) { [weak self] continuation in
            continuationBox.update { $0 = continuation }
            let exchangeTask = Task { [weak self] in
                for await event in exchangeStream {
                    guard event.entityId == objectId || event.entityPath == objectPath else { continue }
                    observationEpoch.update { $0 &+= 1 }
                    let epoch = observationEpoch.value
                    if event.exchangeStateUnavailable == true {
                        observationEpoch.update { _ in invalidate() }
                        continue
                    }
                    let structural: ExchangeState
                    if let state = event.exchangeState,
                       hasInlineStructuralExchangeState(state) {
                        structural = state
                    } else {
                        guard let self = self else { continue }
                        do {
                            structural = try await self.getExchangeState(objectId: objectId)
                        } catch {
                            self.log.warning("watch",
                                             "exchange state refetch failed",
                                             error: error,
                                             metadata: ["objectId": objectId])
                            continue
                        }
                    }
                    guard !Task.isCancelled else { break }
                    apply(structural, epoch)
                }
                continuation.finish()
            }

            let midsTask = Task {
                for await mids in midsStream {
                    guard !Task.isCancelled else { break }
                    midsBox.update { current in
                        for (key, value) in mids { current[key] = value }
                    }
                    var input: (epoch: UInt64, state: ExchangeState, mids: [String: String])?
                    observationEpoch.update { epoch in
                        guard !stopped.value, !Task.isCancelled, let base = structuralBox.value else { return }
                        input = (epoch, base, midsBox.value)
                    }
                    guard let input else { continue }
                    let revalued = estimates(input.state.revalued(with: input.mids), input.mids)
                    observationEpoch.update { epoch in
                        guard !stopped.value, !Task.isCancelled, epoch == input.epoch else { return }
                        stateBox.update { $0 = revalued }
                        visible.observe(revalued)
                        continuation.yield(revalued)
                    }
                }
            }

            let refreshTask = Task {
                while !Task.isCancelled {
                    let interval = min(60000, max(5000, structuralBox.value?.stateRefreshIntervalMs ?? 30000))
                    do { try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000) } catch { break }
                    guard (structuralBox.value?.stateRefreshIntervalMs ?? 0) > 0 else { continue }
                    await refetch()
                }
            }
            stopUpdates.update { $0 = {
                exchangeTask.cancel(); midsTask.cancel(); refreshTask.cancel()
                continuation.finish()
            } }
            continuation.onTermination = { [ws] _ in
                Task { await ws.removePositionFillObserver(fillObserverId) }
                exchangeTask.cancel(); midsTask.cancel(); refreshTask.cancel()
            }
        }

        return ExchangeStateWatchStream(
            state: streamState,
            exchangeState: stateBox,
            updates: updates,
            stop: { [ws, weak self] in
                observationEpoch.update { current in stopped.update { $0 = true }; current &+= 1 }
                stopUpdates.value?()
                await ws.removePositionFillObserver(fillObserverId)
                statusTask.cancel()
                expiryTask.update { $0?.cancel(); $0 = nil }
                recoveryTask.update { $0?.cancel(); $0 = nil }
                await ws.removeGapHandler(gapId)
                self?.unregisterExchangeStateRefresher(objectId: objectId, id: refresherId)
                await ws.unwatchPath(objectPath)
                await ws.releasePriceMarkets(priceInterest)
                await ws.releaseMids(allMarkets: false)
            },
            refresh: { Task { await refetch() } }
        )
    }

    /// Register a re-read hook for a live `watchExchangeState` on `objectId`.
    /// Returns the id to pass to ``unregisterExchangeStateRefresher``.
    func registerExchangeStateRefresher(objectId: String, _ refresh: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        exchangeStateRefreshers.update { $0[objectId, default: [:]][id] = refresh }
        return id
    }

    func unregisterExchangeStateRefresher(objectId: String, id: UUID) {
        exchangeStateRefreshers.update { table in
            table[objectId]?.removeValue(forKey: id)
            if table[objectId]?.isEmpty == true { table.removeValue(forKey: objectId) }
        }
    }

    /// Ask every live `watchExchangeState` for `objectId` to re-read. Called
    /// when an order's accounting completion was learned through a read — the
    /// moment the account push for that commit is most likely to have been lost.
    func refreshExchangeStateWatches(objectId: String) {
        let hooks = exchangeStateRefreshers.value[objectId] ?? [:]
        for hook in hooks.values { hook() }
    }

    /// Watch real-time funding payment events for an exchange Arca object.
    /// Resolves the object path from `objectId`, creates a path-scoped watch,
    /// then yields each funding payment with its ``EventEnvelope`` for correlation.
    /// Call `stop()` when done.
    ///
    /// - Parameter objectId: Exchange Arca object ID
    public func watchFunding(objectId: String) async throws -> FundingWatchStream {
        await ws.ensureConnected()

        let detail = try await getObjectDetail(objectId: objectId)
        let objectPath = detail.object.path

        let state = SendableBox<WatchStreamState>(.connected)

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected {
                    state.update { $0 = .reconnecting }
                } else if s == .connected {
                    state.update { $0 = .connected }
                }
            }
        }

        await ws.watchPath(objectPath)

        let fundingStream = await ws.fundingEvents()
        let updates = AsyncStream<(FundingPayment, EventEnvelope)> { continuation in
            let task = Task {
                for await (payment, event) in fundingStream {
                    guard event.entityId == objectId else { continue }
                    let envelope = EventEnvelope(from: event)
                    continuation.yield((payment, envelope))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        return FundingWatchStream(
            state: state,
            updates: updates,
            stop: { [ws] in
                statusTask.cancel()
                await ws.unwatchPath(objectPath)
            }
        )
    }

    /// Watch fills (trade history) for an exchange Arca object.
    ///
    /// Two-phase fill delivery with envelope-based correlation:
    /// 1. `fill.previewed` — instant preview with venue data (matched by `correlationId`)
    /// 2. `fill.recorded` — authoritative fill replaces preview (matched by `correlationId`)
    ///
    /// A convergence timeout fires if a preview doesn't receive its authoritative
    /// update within the timeout window. On reconnect, re-fetches from REST to reconcile gaps.
    ///
    /// **Which surface should I read?**
    /// `FillWatchStream` exposes two views of the same underlying data:
    ///
    /// - `fills` (`SendableBox<[Fill]>`) — the **already merged** activity-feed view.
    ///   Preview rows are replaced in place by the authoritative `fill.recorded`
    ///   row using stable venue `fillId`, so each execution remains distinct.
    ///   **Use this for activity feeds, trade history tables, P&L cards, and any
    ///   UI that should show one row per fill.**
    /// - `updates` (`AsyncStream<(Fill, RealmEvent)>`) — the **raw transition
    ///   stream**. Yields both phases as separate events: the preview, then the
    ///   recorded replacement. Consuming `updates` directly without doing your
    ///   own correlation will produce duplicate rows. Use this only when you
    ///   need to react to the preview→recorded transition itself (e.g. a
    ///   "pending → confirmed" animation on a freshly placed order).
    ///
    /// `id` differs between the two phases (preview's `id` is the venue's
    /// `simFillId`; recorded's `id` is the platform's position-ledger row), so
    /// dedupe by stable `fillId` (falling back to row `id`), never by order ID.
    ///
    /// - Parameters:
    ///   - objectId: Exchange Arca object ID
    ///   - market: Optional market filter (canonical coin ID)
    ///   - limit: History page size (default 100; at most 1,000 pages per recovery)
    public func watchFills(
        objectId: String,
        market: String? = nil,
        limit: Int? = nil
    ) async throws -> FillWatchStream {
        await ws.ensureConnected()
        let detail = try await getObjectDetail(objectId: objectId)
        let path = detail.object.path
        let state = SendableBox<WatchStreamState>(.loading)
        let box = SendableBox<[Fill]>([])
        let stopped = SendableBox(false)
        let timers = SendableBox<[String: Task<Void, Never>]>([:])
        let callbacks = SendableBox<[UUID: @Sendable (String) -> Void]>([:])
        let revision = SendableBox(0)
        let requests = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let transitions = AsyncStream<(Fill, RealmEvent)>.makeStream()
        let requestRecovery: @Sendable () -> Void = {
            guard !stopped.value else { return }
            revision.update { $0 += 1; requests.continuation.yield($0) }
        }
        // Register the raw listener before any watch or REST bootstrap can emit.
        let events = await ws.events
        let eventTask = Task {
            for await event in events {
                guard !stopped.value, event.entityPath == path || (event.entityPath == nil && event.entityId == objectId) else { continue }
                let fill: Fill
                if event.type == "fill.recorded", let recorded = event.recordedFill {
                    fill = recorded
                } else if event.type == "fill.previewed", let preview = event.executionFill {
                    fill = Fill(id: preview.id.rawValue, operationId: nil, fillId: preview.id.rawValue,
                        orderOperationId: nil, orderId: preview.orderId.rawValue, market: preview.market,
                        side: preview.side, size: preview.size, price: preview.price, direction: nil,
                        startPosition: nil, fee: preview.fee, exchangeFee: nil, platformFee: nil,
                        builderFee: preview.builderFee, realizedPnl: preview.realizedPnl, resultingPosition: nil,
                        isLiquidation: preview.isLiquidation, createdAt: preview.createdAt, isTrigger: nil,
                        tpsl: nil, triggerPx: nil, liquidationKind: nil, closeReason: nil)
                } else { continue }
                guard market == nil || fill.market == market else { continue }
                let key = fill.fillId ?? fill.id
                box.update { $0 = mergeWatchedFills($0, [fill]) }
                if fill.operationId?.isEmpty == false {
                    timers.update { $0.removeValue(forKey: key)?.cancel() }
                } else if !box.value.contains(where: { ($0.fillId ?? $0.id) == key && $0.operationId?.isEmpty == false }) {
                    let correlation = event.correlationId ?? fill.orderId ?? key
                    timers.update { map in
                        guard map[key] == nil else { return }
                        map[key] = Task {
                            try? await Task.sleep(nanoseconds: FillWatchStream.convergenceTimeoutNs)
                            guard !Task.isCancelled, !stopped.value else { return }
                            for callback in callbacks.value.values { callback(correlation) }
                        }
                    }
                }
                transitions.continuation.yield((fill, event))
            }
        }
        let statuses = await ws.statusStream
        let statusTask = Task {
            for await status in statuses where status == .disconnected {
                if !stopped.value && state.value != .loading { state.update { $0 = .reconnecting } }
            }
        }
        let gap = await ws.onGap { _ in requestRecovery() }
        let auth = await ws.onAuthenticated { requestRecovery() }
        await ws.watchPath(path)
        let worker = Task { [weak self] in
            var completed = 0
            for await requested in requests.stream {
                guard let self, !Task.isCancelled, !stopped.value else { break }
                guard requested > completed else { continue }
                var covered = requested
                for attempt in 0..<3 {
                    var acknowledged = false
                    do { try await fillWatchReady(self.ws, path: path); acknowledged = true }
                    catch { if Task.isCancelled { return } }
                    covered = revision.value
                    do {
                        let snapshot = try await self.fillWatchSnapshot(objectId: objectId, market: market, limit: limit)
                        try Task.checkCancellation()
                        guard !stopped.value else { return }
                        box.update { $0 = mergeWatchedFills($0, snapshot) }
                        let recorded = Set(box.value.filter { $0.operationId?.isEmpty == false }.map { $0.fillId ?? $0.id })
                        timers.update { map in for key in recorded { map.removeValue(forKey: key)?.cancel() } }
                        if acknowledged { state.update { $0 = .connected }; break }
                    } catch {
                        if Task.isCancelled { return }
                        self.log.warning("watch", "fills recovery snapshot failed", error: error, metadata: ["objectId": objectId])
                    }
                    if attempt < 2 { try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 100_000_000) }
                    else { state.update { $0 = .reconnecting } }
                }
                completed = covered
            }
        }
        let stop: @Sendable () async -> Void = { [ws] in
            stopped.update { $0 = true }
            requests.continuation.finish(); worker.cancel(); eventTask.cancel(); statusTask.cancel()
            transitions.continuation.finish()
            timers.update { map in for timer in map.values { timer.cancel() }; map.removeAll() }
            await ws.removeGapHandler(gap)
            await ws.removeAuthenticatedHandler(auth)
            await ws.unwatchPath(path)
        }
        requestRecovery()
        await state.wait(until: { $0 != .loading })
        if Task.isCancelled { await stop(); throw CancellationError() }
        return FillWatchStream(state: state, fills: box, updates: transitions.stream, stop: stop, convergenceCallbacks: callbacks)
    }

    /// Subscribe to raw real-time candle events (no history blending).
    ///
    /// **For candlestick charts, use ``watchCandleChart(market:interval:count:)``
    /// instead** — it loads historical candles, merges live events, and handles
    /// reconnection gaps automatically.
    ///
    /// This method returns a raw event stream. Each `CandleEvent` contains a
    /// single candle; your app is responsible for maintaining the chart array.
    /// Call `stop()` when done.
    ///
    /// - Parameters:
    ///   - coins: Canonical coin IDs to watch (e.g. `["hl:0:BTC", "hl:0:ETH"]`)
    ///   - intervals: Candle intervals (e.g. `[.oneMinute, .fiveMinutes]`)
    public func watchCandles(coins: [String], intervals: [CandleInterval]) async throws -> CandleWatchStream {
        await ws.ensureConnected()

        let state = SendableBox<WatchStreamState>(.connected)

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected {
                    state.update { $0 = .reconnecting }
                } else if s == .connected {
                    state.update { $0 = .connected }
                }
            }
        }

        await ws.acquireCandles(coins: coins, intervals: intervals)

        let candleStream = await ws.candleEvents()
        let coinSet = Set(coins)

        let updates = AsyncStream<CandleEvent> { continuation in
            let task = Task {
                for await event in candleStream {
                    if coinSet.isEmpty || coinSet.contains(event.market) {
                        continuation.yield(event)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        return CandleWatchStream(
            state: state,
            updates: updates,
            stop: { [ws] in
                statusTask.cancel()
                await ws.releaseCandles(coins: coins, intervals: intervals)
            }
        )
    }

    /// Watch real-time open-interest + 24h-notional bar updates for one or more
    /// markets. Resolves once the WebSocket is connected; OI is a Tier-3 ambient
    /// stream (slow-moving, self-correcting, no gap recovery).
    ///
    /// Each `OIEvent` contains a single bar. `isClosed` is true on a finalized
    /// (rolled-over) bucket. Call `stop()` when done.
    ///
    /// - Parameters:
    ///   - coins: Canonical coin IDs to watch (e.g. `["hl:0:BTC", "hl:0:ETH"]`)
    ///   - intervals: OI intervals (defaults to `[.oneMinute, .fiveMinutes]`)
    public func watchOI(coins: [String], intervals: [CandleInterval] = [.oneMinute, .fiveMinutes]) async throws -> OIWatchStream {
        await ws.ensureConnected()

        let state = SendableBox<WatchStreamState>(.connected)

        let statusStream = await ws.statusStream
        let statusTask = Task {
            for await s in statusStream {
                if s == .disconnected {
                    state.update { $0 = .reconnecting }
                } else if s == .connected {
                    state.update { $0 = .connected }
                }
            }
        }

        await ws.acquireOI(coins: coins, intervals: intervals)

        let oiStream = await ws.oiEvents()
        let coinSet = Set(coins)

        let updates = AsyncStream<OIEvent> { continuation in
            let task = Task {
                for await event in oiStream {
                    if coinSet.isEmpty || coinSet.contains(event.market) {
                        continuation.yield(event)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        return OIWatchStream(
            state: state,
            updates: updates,
            stop: { [ws] in
                statusTask.cancel()
                await ws.releaseOI(coins: coins, intervals: intervals)
            }
        )
    }
}
