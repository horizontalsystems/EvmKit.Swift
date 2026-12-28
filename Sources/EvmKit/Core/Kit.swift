import BigInt
import Combine
import Foundation
import HdWalletKit
import HsCryptoKit
import HsToolKit

public class Kit {
    public static let defaultGasLimit = 21000

    private var cancellables = Set<AnyCancellable>()
    private let defaultMinAmount: BigUInt = 1

    private let lastBlockHeightSubject = PassthroughSubject<Int, Never>()
    private let syncStateSubject = PassthroughSubject<SyncState, Never>()
    private let accountStateSubject = PassthroughSubject<AccountState, Never>()

    private let blockchain: IBlockchain
    private let nonceProvider: NonceProvider
    public let transactionManager: TransactionManager
    public let transactionStorage: TransactionStorage
    public let transactionSyncerStateStorage: TransactionSyncerStateStorage
    private let transactionSyncManager: TransactionSyncManager
    private let decorationManager: DecorationManager
    public let eip20Storage: Eip20Storage
    private let state: EvmKitState

    public let address: Address

    public let chain: Chain
    public let uniqueId: String
    public let transactionProvider: ITransactionProvider

    public let logger: Logger

    init(blockchain: IBlockchain, nonceProvider: NonceProvider, transactionManager: TransactionManager, transactionSyncManager: TransactionSyncManager,
         transactionStorage: TransactionStorage, transactionSyncerStateStorage: TransactionSyncerStateStorage,
         state: EvmKitState = EvmKitState(), address: Address, chain: Chain, uniqueId: String,
         transactionProvider: ITransactionProvider, decorationManager: DecorationManager, eip20Storage: Eip20Storage,
         logger: Logger)
    {
        self.blockchain = blockchain
        self.nonceProvider = nonceProvider
        self.transactionManager = transactionManager
        self.transactionSyncManager = transactionSyncManager
        self.transactionStorage = transactionStorage
        self.transactionSyncerStateStorage = transactionSyncerStateStorage
        self.state = state
        self.address = address
        self.chain = chain
        self.uniqueId = uniqueId
        self.transactionProvider = transactionProvider
        self.decorationManager = decorationManager
        self.eip20Storage = eip20Storage
        self.logger = logger

        // The cached values are replaced by the next sync, so the kit starts without them if they cannot be read.
        do {
            try state.update(accountState: blockchain.accountState)
        } catch {
            logger.error("Can't read account state: \(type(of: error))")
        }

        do {
            try state.update(lastBlockHeight: blockchain.lastBlockHeight)
        } catch {
            logger.error("Can't read last block height: \(type(of: error))")
        }

        transactionManager.fullTransactionsPublisher
            .sink { [weak self] _ in
                self?.blockchain.syncAccountState()
            }
            .store(in: &cancellables)
    }

    deinit {
        // The running sync holds its manager and the storages until it finishes.
        transactionSyncManager.stop()
    }
}

// Public API Extension

public extension Kit {
    var lastBlockHeight: Int? {
        state.lastBlockHeight
    }

    var accountState: AccountState? {
        state.accountState
    }

    var syncState: SyncState {
        blockchain.syncState
    }

    var transactionsSyncState: SyncState {
        transactionSyncManager.state
    }

    var receiveAddress: Address {
        address
    }

    var lastBlockHeightPublisher: AnyPublisher<Int, Never> {
        lastBlockHeightSubject.eraseToAnyPublisher()
    }

    var syncStatePublisher: AnyPublisher<SyncState, Never> {
        syncStateSubject.eraseToAnyPublisher()
    }

    var transactionsSyncStatePublisher: AnyPublisher<SyncState, Never> {
        transactionSyncManager.statePublisher
    }

    var accountStatePublisher: AnyPublisher<AccountState, Never> {
        accountStateSubject.eraseToAnyPublisher()
    }

    var allTransactionsPublisher: AnyPublisher<([FullTransaction], Bool), Never> {
        transactionManager.fullTransactionsPublisher
    }

    func start() {
        blockchain.start()
        transactionSyncManager.sync()
    }

    func stop() {
        blockchain.stop()
        transactionSyncManager.stop()
    }

    func refresh() {
        blockchain.refresh()
        transactionSyncManager.sync()
    }

    func fetchTransaction(hash: Data) async throws -> FullTransaction {
        try await transactionManager.fetchFullTransaction(hash: hash)
    }

    func transactionsPublisher(tagQueries: [TransactionTagQuery]) -> AnyPublisher<[FullTransaction], Never> {
        transactionManager.fullTransactionsPublisher(tagQueries: tagQueries)
    }

    func transactions(tagQueries: [TransactionTagQuery], fromHash: Data? = nil, limit: Int? = nil) throws -> [FullTransaction] {
        try transactionManager.fullTransactions(tagQueries: tagQueries, fromHash: fromHash, limit: limit)
    }

    func allTransactionsAfter(transactionHash: Data? = nil) throws -> [FullTransaction] {
        try transactionManager.fullTransactionsAfter(transactionHash: transactionHash)
    }

    func pendingTransactions(tagQueries: [TransactionTagQuery]) throws -> [FullTransaction] {
        try transactionManager.pendingFullTransactions(tagQueries: tagQueries)
    }

    func transaction(hash: Data) throws -> FullTransaction? {
        try transactionManager.fullTransaction(hash: hash)
    }

    func fullTransactions(byHashes hashes: [Data]) throws -> [FullTransaction] {
        try transactionManager.fullTransactions(byHashes: hashes)
    }

    func fetchRawTransaction(transactionData: TransactionData, gasPrice: GasPrice, gasLimit: Int, nonce: Int? = nil) async throws -> RawTransaction {
        try await fetchRawTransaction(address: transactionData.to, value: transactionData.value, transactionInput: transactionData.input, gasPrice: gasPrice, gasLimit: gasLimit, nonce: nonce)
    }

    func fetchRawTransaction(address: Address, value: BigUInt, transactionInput: Data = Data(), gasPrice: GasPrice, gasLimit: Int, nonce: Int? = nil) async throws -> RawTransaction {
        let resolvedNonce: Int

        if let nonce {
            resolvedNonce = nonce
        } else {
            resolvedNonce = try await nonceProvider.nonce(defaultBlockParameter: .pending)
        }

        return RawTransaction(gasPrice: gasPrice, gasLimit: gasLimit, to: address, value: value, data: transactionInput, nonce: resolvedNonce)
    }

    func nonce(defaultBlockParameter: DefaultBlockParameter) async throws -> Int {
        try await nonceProvider.nonce(defaultBlockParameter: defaultBlockParameter)
    }

    func tagTokens() throws -> [TagToken] {
        try transactionManager.tagTokens()
    }

    func send(rawTransaction: RawTransaction, signature: Signature) async throws -> FullTransaction {
        let transaction = try await blockchain.send(rawTransaction: rawTransaction, signature: signature)
        return transactionManager.handleSent(transaction: transaction)
    }

    var debugInfo: String {
        var lines = [String]()

        lines.append("ADDRESS: \(address.hex)")

        return lines.joined(separator: "\n")
    }

    func fetchStorageAt(contractAddress: Address, positionData: Data, defaultBlockParameter: DefaultBlockParameter = .latest) async throws -> Data {
        try await blockchain.getStorageAt(contractAddress: contractAddress, positionData: positionData, defaultBlockParameter: defaultBlockParameter)
    }

    func fetchCall(contractAddress: Address, data: Data, defaultBlockParameter: DefaultBlockParameter = .latest) async throws -> Data {
        try await blockchain.call(contractAddress: contractAddress, data: data, defaultBlockParameter: defaultBlockParameter)
    }

    func fetchEstimateGas(to: Address?, amount: BigUInt, gasPrice: GasPrice) async throws -> Int {
        // without address - provide default gas limit
        guard let to else {
            return Kit.defaultGasLimit
        }

        // if amount is 0 - set default minimum amount
        let resolvedAmount: BigUInt = amount == 0 ? defaultMinAmount : amount

        return try await blockchain.estimateGas(to: to, amount: resolvedAmount, gasLimit: chain.gasLimit, gasPrice: gasPrice, data: nil)
    }

    func fetchEstimateGas(to: Address?, amount: BigUInt?, gasPrice: GasPrice?, data: Data?) async throws -> Int {
        try await blockchain.estimateGas(to: to, amount: amount, gasLimit: chain.gasLimit, gasPrice: gasPrice, data: data)
    }

    func fetchEstimateGas(transactionData: TransactionData, gasPrice: GasPrice? = nil) async throws -> Int {
        try await fetchEstimateGas(to: transactionData.to, amount: transactionData.value, gasPrice: gasPrice, data: transactionData.input)
    }

    internal func fetch<T>(rpcRequest: JsonRpc<T>) async throws -> T {
        try await blockchain.fetch(rpcRequest: rpcRequest)
    }

    func add(transactionSyncer: ITransactionSyncer) {
        transactionSyncManager.add(syncer: transactionSyncer)
    }

    func set(syncers: [ITransactionSyncer]) {
        transactionSyncManager.set(syncers: syncers)
    }

    var ethereumSyncer: ITransactionSyncer {
        EthereumTransactionSyncer(provider: transactionProvider, storage: transactionSyncerStateStorage, logger: logger)
    }

    var internalSyncer: ITransactionSyncer {
        InternalTransactionSyncer(provider: transactionProvider, storage: transactionStorage)
    }

    func add(nonceProvider: INonceProvider) {
        self.nonceProvider.add(provider: nonceProvider)
    }

    func add(methodDecorator: IMethodDecorator) {
        decorationManager.add(methodDecorator: methodDecorator)
    }

    func add(eventDecorator: IEventDecorator) {
        decorationManager.add(eventDecorator: eventDecorator)
    }

    func add(transactionDecorator: ITransactionDecorator) {
        decorationManager.add(transactionDecorator: transactionDecorator)
    }

    func add(extraDecorator: IExtraDecorator) {
        decorationManager.add(extraDecorator: extraDecorator)
    }

    func decorate(transactionData: TransactionData) -> TransactionDecoration? {
        decorationManager.decorateTransaction(from: address, transactionData: transactionData)
    }

    func transferTransactionData(to: Address, value: BigUInt) -> TransactionData {
        transactionManager.etherTransferTransactionData(to: to, value: value)
    }

    func statusInfo() -> [(String, Any)] {
        [
            ("Last Block Height", "\(state.lastBlockHeight.map { "\($0)" } ?? "N/A")"),
            ("Sync State", blockchain.syncState.description),
            ("Blockchain Source", blockchain.source),
            ("Nodes", blockchain.nodesStatus),
            ("Transactions Source", "Infura.io, Etherscan.io"),
        ]
    }
}

extension Kit: IBlockchainDelegate {
    func onUpdate(lastBlockHeight: Int) {
        guard state.update(lastBlockHeight: lastBlockHeight) else {
            return
        }

        lastBlockHeightSubject.send(lastBlockHeight)
        transactionSyncManager.syncOnNewBlock()
    }

    func onUpdate(accountState: AccountState) {
        guard state.update(accountState: accountState) else {
            return
        }

        accountStateSubject.send(accountState)
    }

    func onUpdate(syncState: SyncState) {
        syncStateSubject.send(syncState)
    }
}

extension Kit {
    public static func clear(exceptFor excludedFiles: [String]) throws {
        let fileManager = FileManager.default
        let fileUrls = try fileManager.contentsOfDirectory(at: dataDirectoryUrl(), includingPropertiesForKeys: nil)

        for filename in fileUrls {
            if !excludedFiles.contains(where: { filename.lastPathComponent.contains($0) }) {
                try fileManager.removeItem(at: filename)
            }
        }
    }

    public static func instance(address: Address, chain: Chain, rpcSource: RpcSource, transactionSource: TransactionSource, walletId: String, minLogLevel: Logger.Level = .error) throws -> Kit {
        let logger = Logger(minLogLevel: minLogLevel)
        let uniqueId = "\(walletId)-\(chain.id)"

        let networkManager = NetworkManager(logger: logger)

        let syncer: IRpcSyncer
        let reachabilityManager = ReachabilityManager()

        switch rpcSource {
        case let .httpPool(nodes):
            let apiProvider = NodeApiProvider(networkManager: networkManager, nodes: nodes)
            syncer = ApiRpcSyncer(rpcApiProvider: apiProvider, reachabilityManager: reachabilityManager, syncInterval: chain.syncInterval)
        case let .webSocket(url, auth):
            let socket = WebSocket(url: url, reachabilityManager: reachabilityManager, auth: auth, logger: logger)
            syncer = WebSocketRpcSyncer.instance(socket: socket, logger: logger)
        }

        let transactionBuilder = TransactionBuilder(chain: chain, address: address)
        let transactionProvider: ITransactionProvider = transactionProvider(transactionSource: transactionSource, address: address, chainId: chain.id, logger: logger)

        let storage: IApiStorage = try ApiStorage(databaseDirectoryUrl: dataDirectoryUrl(), databaseFileName: "api-\(uniqueId)")
        let blockchain = RpcBlockchain.instance(address: address, storage: storage, syncer: syncer, transactionBuilder: transactionBuilder, logger: logger)

        let transactionStorage = try TransactionStorage(databaseDirectoryUrl: dataDirectoryUrl(), databaseFileName: "transactions-\(uniqueId)", logger: logger)
        let transactionSyncerStateStorage = try TransactionSyncerStateStorage(databaseDirectoryUrl: dataDirectoryUrl(), databaseFileName: "transaction-syncer-states-\(uniqueId)")

        let decorationManager = DecorationManager(userAddress: address, storage: transactionStorage)
        let transactionManager = TransactionManager(userAddress: address, storage: transactionStorage, decorationManager: decorationManager, blockchain: blockchain, transactionProvider: transactionProvider, logger: logger)
        let transactionSyncManager = TransactionSyncManager(transactionManager: transactionManager, logger: logger)

        // Transaction syncers are not added here; each consumer composes its own set,
        // e.g. evmKit.set(syncers: [evmKit.ethereumSyncer, evmKit.internalSyncer, ...]).

        let nonceProvider = NonceProvider()
        nonceProvider.add(provider: blockchain)

        let eip20Storage = try Eip20Storage(databaseDirectoryUrl: dataDirectoryUrl(), databaseFileName: "eip20-\(uniqueId)", logger: logger)

        let kit = Kit(
            blockchain: blockchain, nonceProvider: nonceProvider, transactionManager: transactionManager, transactionSyncManager: transactionSyncManager,
            transactionStorage: transactionStorage, transactionSyncerStateStorage: transactionSyncerStateStorage,
            address: address, chain: chain, uniqueId: uniqueId, transactionProvider: transactionProvider, decorationManager: decorationManager,
            eip20Storage: eip20Storage, logger: logger
        )

        blockchain.delegate = kit

        decorationManager.add(transactionDecorator: EthereumDecorator(address: address))

        return kit
    }

    private static func transactionProvider(transactionSource: TransactionSource, address: Address, chainId: Int, logger: Logger) -> ITransactionProvider {
        switch transactionSource.type {
        case let .etherscan(apiBaseUrl, _, apiKeys):
            return EtherscanTransactionProvider(baseUrl: apiBaseUrl, apiKeys: apiKeys, address: address, chainId: chainId, logger: logger)
        }
    }

    private static func dataDirectoryUrl() throws -> URL {
        let fileManager = FileManager.default

        let url = try fileManager
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ethereum-kit", isDirectory: true)

        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)

        return url
    }
}

public extension Kit {
    @available(*, deprecated, message: "Use ExternalSigner.signed(message:isLegacy:), so that the kit does not receive the private key.")
    static func sign(message: Data, privateKey: Data, isLegacy: Bool = false) throws -> Data {
        try PrivateKeySigner(privateKey: privateKey).signSync(digest: EthSigner.digest(message: message, isLegacy: isLegacy))
    }

    @available(*, deprecated, message: "Use ExternalSigner.signed(message:isLegacy:), so that the kit does not receive the seed.")
    static func sign(message: Data, seed: Data, isLegacy: Bool = false) throws -> Data {
        let privateKey = try Signer.privateKey(seed: seed, chain: .ethereum)
        return try PrivateKeySigner(privateKey: privateKey).signSync(digest: EthSigner.digest(message: message, isLegacy: isLegacy))
    }

    static func call(networkManager: NetworkManager, rpcSource: RpcSource, contractAddress: Address, data: Data, defaultBlockParameter: DefaultBlockParameter = .latest) async throws -> Data {
        let rpcApiProvider = try NodeApiProvider.instance(networkManager: networkManager, rpcSource: rpcSource)

        let rpc = RpcBlockchain.callRpc(contractAddress: contractAddress, data: data, defaultBlockParameter: defaultBlockParameter)
        return try await rpcApiProvider.fetch(rpc: rpc)
    }

    static func getTransactionReceipt(networkManager: NetworkManager, rpcSource: RpcSource, hash: Data) async throws -> RpcTransactionReceipt {
        let rpcApiProvider = try NodeApiProvider.instance(networkManager: networkManager, rpcSource: rpcSource)

        let rpc = RpcBlockchain.getTransactionReceiptRpc(hash: hash)
        return try await rpcApiProvider.fetch(rpc: rpc)
    }

    static func estimateGas(networkManager: NetworkManager, rpcSource: RpcSource, chain: Chain, from: Address, to: Address?, amount: BigUInt?, gasPrice: GasPrice, data: Data?) async throws -> Int {
        try await RpcBlockchain.estimateGas(networkManager: networkManager, rpcSource: rpcSource, from: from, to: to, amount: amount, gasLimit: chain.gasLimit, gasPrice: gasPrice, data: data)
    }

    static func estimateGas(networkManager: NetworkManager, rpcSource: RpcSource, chain: Chain, from: Address, transactionData: TransactionData, gasPrice: GasPrice) async throws -> Int {
        try await estimateGas(networkManager: networkManager, rpcSource: rpcSource, chain: chain, from: from, to: transactionData.to, amount: transactionData.value, gasPrice: gasPrice, data: transactionData.input)
    }
}

public extension Kit {
    enum KitError: Error {
        case weakReference
    }

    enum SyncError: Error {
        case notStarted
        case noNetworkConnection
    }

    enum SendError: Error {
        case noAccountState
    }

    enum RpcSourceError: Error {
        case websocketNotSupported
    }
}
