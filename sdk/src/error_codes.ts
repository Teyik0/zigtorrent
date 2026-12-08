export type ErrorCode =
    | "NativeFailure"
    | "EngineClosed"
    | "EngineBusy"
    | "EngineAlreadyOpen"
    | "InvalidHandle"
    | "InvalidTransferHandle"
    | "TransferCapacityExceeded"
    | "GenerationExhausted"
    | "TransferNotPaused"
    | "TransferNotRunning"
    | "MetadataNotReady"
    | "RangeNotReady"
    | "StorageNotReady"
    | "InvalidFileIndex"
    | "InvalidRange"
    | "InvalidReadLength"
    | "InvalidTimeout"
    | "InvalidResumeFlag"
    | "InvalidSeedOptions"
    | "InvalidConnectionLimit"
    | "InvalidListenAddress"
    | "ScopedAddressUnsupported"
    | "InvalidEngineText"
    | "InvalidOutputPath"
    | "InputTooLarge"
    | "ExpectedUnsharedUint8Array"
    | "DetachedArrayBuffer"
    | "WasmBinaryRequired"
    | "NativeEngineRequired"
    | "InvalidNativeAddon"
    | "InvalidNativeResult"
    | "MissingWasmMemory"
    | "InvalidWasmExports"
    | "InvalidEngineSession"
    | "InvalidEngineHandle"
    | "InvalidEngineRead"
    | "InvalidEngineHeader"
    | "InvalidEngineLength"
    | "InvalidEngineSnapshot"
    | "InvalidEngineCounters"
    | "InvalidEngineMetadata"
    | "InvalidAbiSpan"
    | "InvalidAbiHeader"
    | "InvalidAbiLength"
    | "InvalidAbiFile"
    | "InvalidAbiTotal"
    | "BufferTooSmall"
    | "UnexpectedEof"
    | "UnsupportedFormat"
    | "InvalidFormat"
    | "NestingTooDeep"
    | "Overflow"
    | "TooManyKeys"
    | "DuplicateKey"
    | "UnsortedKeys"
    | "LeadingZero"
    | "NegativeZero"
    | "SourceTooLarge"
    | "InvalidFieldType"
    | "InvalidFileMode"
    | "InvalidLength"
    | "InvalidPath"
    | "InvalidPieceLength"
    | "InvalidPieces"
    | "InvalidText"
    | "MissingField"
    | "InvalidMetadata"
    | "InvalidScheme"
    | "MissingExactTopic"
    | "InvalidInfoHash"
    | "ConflictingInfoHash"
    | "InvalidEscape"
    | "InvalidParameter"
    | "TooManyParameters"
    | "UnsupportedExactTopic"
    | "TooManyFiles"
    | "FileLengthMismatch"
    | "HashMismatch"
    | "QueueFull"
    | "InvalidCallback"
    | "InvalidRequestId"
    | "InvalidEngineRequest"
    | "InvalidEngineOperation"
    | "NodeApiFailure"
    | "ConcurrencyUnavailable"
    | "OutOfMemory"
    | "Canceled"
    | "Timeout"
    | "PathAlreadyExists"
    | "FileNotFound"
    | "AccessDenied"
    | "NoSpaceLeft"
    | "SystemResources"
    | "InputOutput"
    | "ConnectionRefused"
    | "ConnectionResetByPeer"
    | "ConnectionTimedOut"
    | "NetworkUnreachable"
    | "HostUnreachable"
    | "NoPeers"
    | "TooManyPeers"
    | "TooManyTrackers"
    | "TrackerFailure"
    | "MetadataRejected"
    | "InfoHashMismatch"
    | "EndOfStream"
    | "InvalidProtocol"
    | "InvalidTrackerList"
    | "TooManyTrackerTiers"
    | "TrackerUrlTooLarge"
    | "InvalidTrackerUrl"
    | "InvalidTrackerIndex"
    | "InvalidTrackerAddress"
    | "TimerOverflow"
    | "AddressFamilyUnsupported"
    | "InvalidDeadline"
    | "UnsupportedTrackerScheme"
    | "CounterExhausted"
    | "InvalidDhtBootstrap"
    | "PrivateTorrentDhtForbidden"
    | "TooManyDhtNodes"
    | "TooManyDhtPeers"
    | "TooManyPackets"
    | "DhtAnnounceRejected"
    | "PexNotNegotiated"
    | "PexInvalidMessage"
    | "PexRateLimited"
    | "PexSourceCapacityExceeded"
    | "PexInvalidHandshake"
    | "TooManyPexPeers"
    | "PexForbiddenAddress"
    | "UploadPieceUnavailable"
    | "UploadIntegrityMismatch"
    | "FileNotSelected"
    | "HttpInvalidResponse"
    | "HttpStatusRejected"
    | "HttpHeaderTooLarge"
    | "HttpBodyTooLarge"
    | "HttpResponseTooLarge"
    | "HttpTruncatedResponse"
    | "HttpContentEncodingUnsupported"
    | "CertificateAuthorityRequired"
    | "CertificateChainEmpty"
    | "CertificateChainLoop"
    | "CertificateExpired"
    | "CertificateHostMismatch"
    | "CertificateInputTooLarge"
    | "CertificateIssuerMismatch"
    | "CertificateKeyUsageInvalid"
    | "CertificateNamesTooLarge"
    | "CertificateNotYetValid"
    | "CertificatePathTooLong"
    | "CertificatePublicKeyInvalid"
    | "CertificatePurposeInvalid"
    | "CertificateServerIsAuthority"
    | "CertificateSignatureInvalid"
    | "CertificateUntrusted"
    | "DerTooLarge"
    | "DuplicateCertificateExtension"
    | "InvalidCertificate"
    | "InvalidCertificateName"
    | "InvalidCertificateSpan"
    | "InvalidCertificateTime"
    | "InvalidDer"
    | "InvalidHostName"
    | "TlsAuthenticationFailed"
    | "TlsConnectionTruncated"
    | "TlsFinishedInvalid"
    | "TlsHandshakeBusy"
    | "TlsHandshakeTooLarge"
    | "TlsInvalidContentType"
    | "TlsInvalidHandshake"
    | "TlsInvalidKdfLength"
    | "TlsInvalidKeyShare"
    | "TlsInvalidRecord"
    | "TlsPeerAlert"
    | "TlsRecordLimit"
    | "TlsRecordTooLarge"
    | "TlsRetryUnsupported"
    | "TlsSequenceExhausted"
    | "TlsTruncatedRecord"
    | "TlsTrustRequired"
    | "TlsUnexpectedMessage"
    | "TlsUnsupportedNegotiation"
    | "TooManyCertificateExtensions"
    | "TooManyCertificateNames"
    | "TooManyCertificates"
    | "TooManyDerNodes"
    | "UnsupportedCertificateAlgorithm"
    | "UnsupportedCertificateConstraint"
    | "UnsupportedCertificateName"
    | "UnsupportedCertificateVersion"
    | "UnsupportedCriticalCertificateExtension"
    | "UnsupportedDerTag"
    | "InvalidDhtNodeId"
    | "ConflictingPaths"
    | "HardLinkUnsupported"
    | "HybridUnsupported"
    | "InvalidBlock"
    | "InvalidFileTree"
    | "InvalidHashRequest"
    | "InvalidMerkleLayer"
    | "InvalidMerkleState"
    | "InvalidMessageLength"
    | "InvalidMetadataSpan"
    | "InvalidPieceIndex"
    | "InvalidPieceLayers"
    | "InvalidPiecesRoot"
    | "InvalidPort"
    | "MerkleBuilderFinished"
    | "MerkleDepthExceeded"
    | "MerkleEmptyFile"
    | "MerkleFileTooLarge"
    | "MerkleLayerNotRequired"
    | "MerkleRootMismatch"
    | "MissingPieceLayer"
    | "MissingPieceLayers"
    | "NoTransport"
    | "OrphanPieceLayer"
    | "PieceTooLarge"
    | "RequestRejected"
    | "SelectedFilesUnsupported"
    | "TooManyPieces"
    | "TruncationAccepted"
    | "UnexpectedHashResponse"
    | "UnsafePathAccepted"
    | "UnsafeSymlinkAccepted"
    | "UnsolicitedBlock"
    | "UnsupportedFileAttributes"
    | "UnsupportedMetaVersion"
    | "MetainfoTooLarge"
    | "InvalidLayerPlan"
    | "InvalidBuffers"
    | "MismatchedHashResponse"
    | "HashRequestRejected"
    | "HashFrameLimit"
    | "UnknownPiecesRoot"
    | "InvalidHashCount"
    | "IncompleteHashProof"
    | "InvalidMerklePadding"
    | "UnsupportedPeerAddress"
    | "InvalidHybrid"
    | "HybridMismatch"
    | "MessageTooLarge"
    | "ClockWentBackwards"
    | "InputBusy"
    | "InvalidInputBuffer"
    | "SessionFailed"
    | "StorageFlushFailed"
    | "StorageWriteFailed"
    | "TransportWriteFailed"
    | "UnsupportedMessage"
    | "ExpectedRTCDataChannel"
    | "ReliableOrderedChannelRequired"
    | "InvalidPeerId"
    | "InvalidJson"
    | "DuplicateField"
    | "TooManyTokens"
    | "InvalidSdp"
    | "TrackerCounterTooLarge"
    | "InvalidTrackerReply"
    | "InvalidTrackerIdentity"
    | "InvalidTrackerInterval"
    | "OutputTooSmall"
    | "InvalidIceServer"
    | "InvalidTrackerOptions"
    | "InvalidSessionDescription"
    | "InvalidTrackerMessage"
    | "PeerConnectionFailed"
    | "TrackerConnectionClosed"
    | "TrackerConnectionFailed"
    | "TrackerQueueFull"
    | "UnexpectedDataChannel"
    | "UnexpectedTrackerAnswer"
    | "PrivateTorrentUnsupported"
    | "BitfieldOutOfOrder"
    | "ConflictingBlock"
    | "ExtensionsRequired"
    | "InvalidAbortSignal"
    | "InvalidBitfield"
    | "InvalidMetadataBuffers"
    | "InvalidMetadataState"
    | "InvalidTrackerStatus"
    | "MessagePending"
    | "MetadataDisabled"
    | "MetadataFrameLimit"
    | "MetadataNotNegotiated"
    | "MetadataQueueFull"
    | "ReceiverFailed"
    | "SizeMismatch"
    | "TimeOverflow"
    | "UnexpectedPeerData"
    | "UnsolicitedMetadata"
    | "UnsupportedMagnetParameter"
    | "InvalidStorage"
    | "MissingTrackerOffer"
    | "StorageReadFailed"
    | "TruncatedFrame"
    | "UploadQueueFull"
    | "InputEnded"
    | "AutoSeedingUnsupportedFormat"
    | "AutoSeedingSelectedFilesUnsupported"
    | "AddressInUse"
    | "StagePlatformUnsupported"
    | "StageClosed"
    | "StageNotReceiving"
    | "StageNotVerified"
    | "MissingBlocks"
    | "StageIntegrityMismatch"
    | "OverlappingBuffers"
    | "StageCapacityExceeded"
    | "DhtListenerAlreadyRunning"
    | "DhtCacheInvalid"
    | "DhtCacheBusy"
    | "DhtCachePermissions"
    | "DhtCachePathInvalid"
    | "DhtCachePlatformUnsupported"
    | "DhtCacheAlreadyOpen"
    | "DhtCacheClosed"
    | "DhtCacheCapacity"
    | "DhtCacheDuplicate"
    | "DhtCacheFinished"
    | "BufferOverlap"
    | "InvalidDhtListenerOptions"
    | "InvalidDhtListenerSnapshot"
    | "DhtListenerFailed"
    | "InvalidTransport"
    | "UnsupportedTransport"
    | "ConnectionReset"
    | "ConnectionClosed"
    | "InvalidHandshake"
    | "InvalidFilePriority"
    | "FilePriorityCountMismatch"
    | "FilePolicyBusy"
    | "FilePolicyGenerationExhausted"
    | "InvalidFilePolicyGeneration"
    | "FilePolicyNotReady"
    | "FilePolicyNotEnabled"
    | "DynamicSelectionUnsupportedFormat"
    | "DynamicSelectionAutoSeedUnsupported"
    | "InvalidFilePolicySnapshot"
    | "StreamNotReady"
    | "StreamReservationExpired"
    | "StreamWorkRevisionExhausted"
    | "InvalidStreamReservation"
    | "StaleStreamReservation"
    | "InvalidStreamReservationRevision"
    | "StreamReservationLimit"
    | "StreamReservationGenerationExhausted"
    | "InvalidStreamFence"
    | "StaleStreamFence"
    | "InvalidStreamFenceRevision"
    | "StreamFenceLimit"
    | "StreamFenceGenerationExhausted"
    | "StreamFenceCaptureExhausted"
    | "InvalidRateLimit"
    | "InvalidRateSnapshot"
    | "UploadRequestsFull"
    | "InvalidRequestQueue"
    | "InvalidRateScope"
    | "CreationBusy"
    | "InvalidCreationJob"
    | "InvalidCreationSnapshot"
    | "TooManyDirectories"
    | "SourceChanged"
    | "InvalidFileKind"
    | "InvalidFileCount"
    | "PathConflict"
    | "InvalidAnnounce"
    | "TruncatedInput"
    | "PathTooLong"
    | "InvalidCreationOptions"
    | "CreationCleanupFailed"
    | "SuperSeedingRequiresComplete"
    | "LsdMulticastUnsupported"
    | "InvalidLsdHops"
    | "LsdInterfaceRequired"
    | "LsdSocketClosed"
    | "LsdPacketTooLarge"
    | "InvalidLsdSocketOption"
    | "InvalidLsdNetwork"
    | "InvalidLsdCookie"
    | "TooManyLsdTransfers"
    | "InvalidLsdInterface"
    | "LsdClockWentBack"
    | "TooManyLsdHashes"
    | "InvalidLsdAnnounce"
    | "LsdAlreadyInitialized"
    | "LsdNotInitialized"
    | "LsdAlreadyRunning"
    | "DuplicateLsdInterface"
    | "LsdInterfaceConfigurationChanged"
    | "InvalidLsdFeed"
    | "InvalidLsdSubscription"
    | "InvalidLsdStatus"
    | "InvalidLsdOptions"
    | "InvalidLsdSnapshot"
    | "NetworkDown"
    | "LsdInterfaceEnumerationUnsupported"
    | "LsdInterfaceEnumerationTooLarge"
    | "InvalidLsdInterfaceSnapshot"
    | "TooManyLsdInterfaces"
    | "LsdNoEligibleInterfaces"
    | "InvalidIncomingRoute"
    | "DuplicateIncomingHash"
    | "TooManyIncomingRoutes"
    | "InvalidTcpListenerOptions"
    | "InvalidTcpListenerSnapshot"
    | "InvalidNatPmpOptions"
    | "InvalidNatPmpSnapshot"
    | "NatPmpAlreadyRunning"
    | "NatPmpBufferTooSmall"
    | "NatPmpGatewayRefused"
    | "NatPmpInvalidAttempts"
    | "NatPmpInvalidLease"
    | "NatPmpInvalidPort"
    | "NatPmpInvalidResponse"
    | "NatPmpInvalidTimestamp"
    | "NatPmpLeaseExpired"
    | "NatPmpNoResponse"
    | "NatPmpRandomExhausted"
    | "NatPmpResponseMismatch"
    | "NatPmpTooManyPackets"
    | "NatPmpUnsupportedVersion"
    | "SymlinkTargetUnsafe"
    | "SymlinkMismatch"
    | "SymlinkEscapesRoot"
    | "SymlinkMappingUnsupported"
    | "SymlinkPlaceholderModified"
    | "InvalidSymlink"
    | "VirtualFile"
    | "FileTooLarge"
    | "InvalidStorageRange"
    | "InvalidAttributes"
    | "InvalidFileHash"
    | "InvalidList"
    | "InvalidLocalDataHints"
    | "UnsupportedMerkleTorrent"
    | "AmbiguousPieceHashes"
    | "InvalidRootHash"
    | "InvalidHashList"
    | "InvalidPieceCount"
    | "InvalidProofNode"
    | "DuplicateProofNode"
    | "MissingProofHash"
    | "TooManyProofEntries"
    | "InvalidTree"
    | "InvalidMetainfo"
    | "AlgorithmKeyMismatch"
    | "InvalidPublicKey"
    | "InvalidSignatureEncoding"
    | "InvalidSignatures"
    | "InvalidSigner"
    | "SignatureMismatch"
    | "SignerNotFound"
    | "TooManySignatures"
    | "MissingCertificate"
    | "UnsupportedRsaModulus"
    | "UnsortedFiles"
    | "InvalidMetadataSize"
    | "AlreadyVerified"
    | "UnexpectedPayload"
    | "UnsupportedMessageType"
    | "InvalidWebseedList"
    | "TooManyWebseeds"
    | "WebseedUrlTooLarge"
    | "InvalidWebseedCatalog"
    | "InvalidWebseedIndex"
    | "InvalidWebseedRoute"
    | "InvalidCatalog"
    | "QueryUnsupported"
    | "DirectoryUrlRequired"
    | "SourceDisabled"
    | "SourceRouteDenied"
    | "MetadataNotAuthenticated"
    | "ProxyTransportUnavailable"
    | "InvalidProxyDestination"
    | "LocalResolutionRequired"
    | "StatusRejected"
    | "RedirectRejected"
    | "MissingRangeHeaders"
    | "HeaderTooLarge"
    | "TruncatedHeader"
    | "TruncatedBody"
    | "ExcessBody"
    | "EncodingUnsupported"
    | "TransferEncodingUnsupported"
    | "InvalidResponse"
    | "InvalidNumber"
    | "InvalidUrl"
    | "InvalidAddress"
    | "TooManyRanges"
    | "WebseedBusy"
    | "SourceBackoff"
    | "HttpSeedUnsupported"
    | "DhtOperationBusy"
    | "InvalidDhtOperation"
    | "DhtOperationFailed"
    | "InvalidDhtOperationSnapshot"
    | "InvalidWebseedKind"
    | "DhtItemNotFound"
    | "DhtItemLookupRequired"
    | "DhtItemCasMismatch"
    | "DhtItemSequenceStale"
    | "DhtItemPutRejected"
    | "DhtItemSaltTooLarge"
    | "DhtItemKindMismatch"
    | "DhtItemSequenceInvalid"
    | "DhtItemValueTooLarge"
    | "InvalidDhtItemValue"
    | "DhtItemTargetMismatch"
    | "DhtItemNoWritableNodes"
    | "DhtItemSignatureInvalid"
    | "InvalidDhtCrawl"
    | "DhtListenerNotListening"
    | "DhtBootstrapRequired"
    | "DhtScrapeUnavailable"
    | "InvalidResumeFormat"
    | "InvalidResumeData"
    | "MissingResumeInfoHash"
    | "TooManyResumeEntries"
    | "InvalidResumeBitfield"
    | "PortMappingAlreadyRunning"
    | "InvalidPortMappingOptions"
    | "PortMappingCleanupPending"
    | "PortMappingPrivateAddress"
    | "InvalidPortMappingSnapshot"
    | "GatewayRefused"
    | "DeletionRefused"
    | "NoResponse"
    | "UncorrelatedResponse"
    | "InvalidGrant"
    | "InvalidDeletion"
    | "ClientAddressMismatch"
    | "InvalidGateway"
    | "MappingOwnershipLost"
    | "MappingAlreadyExists"
    | "DescriptionRejected"
    | "GatewayAddressMismatch"
    | "GatewayHostnameForbidden"
    | "HttpsGatewayUnsupported"
    | "PermanentLeaseForbidden"
    | "RelativeControlUrlUnsupported"
    | "NoSupportedService"
    | "AmbiguousService"
    | "MissingControlUrl"
    | "ServiceTypeTooLong"
    | "NotRunning"
    | "MissingSoapField"
    | "InvalidExternalAddress"
    | "InvalidIpFilterFlags"
    | "TooManyPortFilterRules"
    | "InvalidPortFilterFlags"
    | "InvalidPortFilterRange"
    | "PortBlocked"
    | "InvalidPeerClass"
    | "CheckQueueFull"
    | "CheckNotQueued"
    | "InvalidCheckQueueLimit"
    | "RecheckUnsupported"
    | "ResumeInfoHashMismatch"
    | "SwarmOptionsUnsupportedFormat"
    | "InvalidSwarmOptions"
    | "InvalidChokerConfig"
    | "IpFilterTransportUnsupported"
    | "TooManyIpFilterRanges"
    | "InvalidIpFilterRange"
    | "IpAddressBlocked"
    | "AlreadyRunning"
    | "InvalidConfig"
    | "InvalidPeerFilter"
    | "ProxyExposureDenied"
    | "InvalidSessionState"
    | "InvalidProxyAddress"
    | "ProxyTypeUnsupported"
    | "ProxyHostnameUnsupported"
    | "SslTorrentRequired"
    | "TcpListenerRequired"
    | "I2pMixedPeerDenied"
    | "I2pTrackerRequiresSam"
    | "TrackerDeferred"
    | "PeerRelayStopped"
    | "PeerRelayFull"
    | "SslCertificateRequired"
    | "SslListenerBusy"
    | "SslTorrentNameTooLong"
    | "SslIdentityTooLarge"
    | "SslIdentityInvalid"
    | "I2pSessionRequired"
    | "I2pSessionBusy"
    | "EncryptionRequired"
    | "MissingObfuscatedInfoHash"
    | "InvalidAnnounceIp"
    | "ProxyDnsUnsupported"
    | "MissingPublicKey"
    | "InvalidSalt"
    | "ConflictingSalt"
    | "ConflictingPublicKey"
    | "InvalidMutableTorrentValue"
    | "MissingInfoHash"
    | "InvalidUpdateUrl"
    | "InvalidOriginator"
    | "InvalidUpdateTorrent"
    | "NotRssFeed"
    | "MissingChannel"
    | "InvalidTtl"
    | "MissingEnclosureUrl"
    | "TooManyItems"
    | "InvalidXml"
    | "InvalidXmlCharacter"
    | "InvalidXmlEncoding"
    | "InvalidXmlName"
    | "MismatchedXml"
    | "MultipleRoots"
    | "TooManyAttributes"
    | "TooManyElements"
    | "TruncatedXml"
    | "UnknownEntity"
    | "XmlDoctypeForbidden"
    | "XmlTooLarge"
    | "DuplicateAttribute"
    | "InvalidAttribute"
    | "InvalidEntity"
    | "InvalidPeerLimit"
    | "RtcTrackersFull"
    | "RtcTrackerAddressRequired"
    | "RtcBindAddressRequired"
    | "RtcDiscoveryFull"
    | "WebSocketSchemeUnsupported"
    | "HolepunchUnavailable"
    | "InvalidAlertQueueSize"
    | "InvalidQueueSettings"
    | "TorrentNotQueued"
    | "PeerTableFull"
    | "InvalidPeerLease"
    | "DhtAddressRequired"
    | "DhtStateTooLarge"
    | "InvalidDhtState"
    | "InvalidDhtSettings"
    | "InvalidDhtRateLimit"
    | "NonPublicDhtAddress"
    | "TooManyDhtTorrents"
    | "DhtTorrentAlreadyRegistered"
    | "InvalidDhtTorrent"
    | "TooManyDhtRouters"
    | "InvalidDhtRouter"
    | "DhtResolverRequired"
    | "DhtDisabled"
    | "InvalidCapacity"
    | "InvalidStorageSettings"
    | "InvalidPartFile"
    | "RenameUnsupported"
    | "SamePath"
    | "NestedPath"
    | "WebseedNotFound"
    | "NoAddress"
    | "CrossDevice"
    | "InvalidStorageResult"
    | "InvalidWebseedListing"
    | "InvalidWebseedAddress"
    | "InvalidMoveFlags"
    | "InvalidWebseedSource"
    | "TrackerUpdatePending"
    | "InvalidTrackerSettings"
    | "ScrapeUnsupported"
    | "TrackerWarning"
    | "InvalidNumWant"
    | "ScrapeTorrentMissing"
    | "InvalidScrapeCount"
    | "InvalidScrapeInterval"
    | "TrackerRetired"
    | "InvalidTrackerTier"
    | "InvalidTrackerListing"
    | "NotFeedTorrent"
    | "FeedNotMultiFile"
    | "InvalidFeedDictionary"
    | "InvalidFeedLink"
    | "InvalidArchive"
    | "FeedItemMissingSha1"
    | "FeedIsArchive"
    | "FeedNotArchive"
    | "FeedSubscriptionFull"
    | "FeedSubscriptionNotFound"
    | "FeedSubscriptionsExhausted"
    | "LocalTrackerNotFound"
    | "PieceNotAvailable"
    | "InvalidPiecePriority"
    | "PiecePriorityCountMismatch"
    | "TooManyPieceReads"
    | "PieceControlsUnavailable"
    | "InvalidDownloadQueue"
    | "TooManyDeadlines"
    | "InvalidTurnUrl"
    | "TurnServersFull"
    | "TurnSchemeUnsupported"
    | "TurnTlsUnsupported"
    | "TurnTransportUnsupported"
    | "TurnServerAddressRequired"
    | "TurnCredentialBounds"
    | "TurnCredentialEncodingUnsupported"
    | "ActiveTransfersExhausted"
    | "Aborted"
    | "AcceptedNonPublicAddress"
    | "AcceptedTruncatedEnvelope"
    | "AcceptedTruncation"
    | "ActionLimitExceeded"
    | "ActionQueueFull"
    | "AddressFamilyMismatch"
    | "AddressUnavailable"
    | "AddressUnsupported"
    | "AlertTimeout"
    | "AliasLimit"
    | "AliasLoop"
    | "AliasedIpFilterStorage"
    | "AllocatorRequired"
    | "AllowedFastFull"
    | "AlreadyConnected"
    | "AlreadyReported"
    | "AlreadyStarted"
    | "AlreadyTerminated"
    | "AnalysisFail"
    | "AntivirusInterference"
    | "ApiLevelQueryFailed"
    | "AppDataDirUnavailable"
    | "ArgumentsInvalid"
    | "AssociationClosed"
    | "AttemptCapacity"
    | "AuthenticationFailed"
    | "AuthenticationRejected"
    | "AuthenticationUnsupported"
    | "Bad"
    | "BadBufferSize"
    | "BadFd"
    | "BadGzipHeader"
    | "BadHeader"
    | "BadMagic"
    | "BadName"
    | "BadPathName"
    | "BadString"
    | "BadSymtab"
    | "BadToken"
    | "BadVersion"
    | "BadZlibHeader"
    | "BlockOversize"
    | "BlockedByFirewall"
    | "BodyMismatch"
    | "BrokenPipe"
    | "BufferInvalid"
    | "BufferUnderrun"
    | "BuffersNotRegistered"
    | "CCompilerCannotFindHeaders"
    | "CCompilerCrashed"
    | "CCompilerExitCode"
    | "CacheCheckFailed"
    | "CancelRequested"
    | "CarriedBytesTooLarge"
    | "CertificateAlgorithmMismatch"
    | "CertificateAuthorityBundleTooBig"
    | "CertificateBundleLoadFailure"
    | "CertificateFieldHasInvalidLength"
    | "CertificateFieldHasWrongDataType"
    | "CertificateHasInvalidBitString"
    | "CertificateHasUnrecognizedObjectId"
    | "CertificateIssuerNotFound"
    | "CertificateSignatureAlgorithmMismatch"
    | "CertificateSignatureAlgorithmUnsupported"
    | "CertificateSignatureInvalidLength"
    | "CertificateSignatureNamedCurveUnsupported"
    | "CertificateSignatureUnsupportedBitCount"
    | "CertificateTimeInvalid"
    | "CertificateTooLarge"
    | "CertificateTorrentNameMismatch"
    | "ChecksumFailure"
    | "ClockRegression"
    | "ClockUnavailable"
    | "CloseDrainLimit"
    | "Closed"
    | "CodepointTooLarge"
    | "CompletionQueueOvercommitted"
    | "CompressedSizeMismatch"
    | "CompressionLimit"
    | "CompressionUnsupported"
    | "CompromisedData"
    | "ConfigurationTooLarge"
    | "ConflictingAlias"
    | "ConflictingTrackerPolicy"
    | "ConnectionAborted"
    | "ConnectionCapacityExceeded"
    | "ConnectionClose"
    | "ConnectionExpired"
    | "ConnectionFin"
    | "ConnectionNotReady"
    | "ConnectionPending"
    | "ContentOversize"
    | "ContentTooLarge"
    | "ContextTooLong"
    | "CorruptInput"
    | "CorruptPasswordFile"
    | "CorruptedData"
    | "CounterContention"
    | "CrcError"
    | "CrcMismatch"
    | "CurrentDirUnlinked"
    | "DanglingSurrogateHalf"
    | "DarwinSdkNotFound"
    | "DcepAliasedBuffer"
    | "DcepAssociationAbortRequired"
    | "DcepCanceled"
    | "DcepChannelBusy"
    | "DcepChannelClosed"
    | "DcepChannelClosing"
    | "DcepChannelNotOpen"
    | "DcepInvalidLength"
    | "DcepInvalidReliability"
    | "DcepInvalidStream"
    | "DcepInvalidStreamCount"
    | "DcepInvalidUtf8"
    | "DcepMessageTooLarge"
    | "DcepNoPendingControl"
    | "DcepPartialReliabilityAbsent"
    | "DcepTruncated"
    | "DcepUnexpectedAck"
    | "DcepUnexpectedUnorderedData"
    | "DcepUnorderedControl"
    | "DcepUnsupportedChannel"
    | "DcepUnsupportedMessage"
    | "DcepUnsupportedPpid"
    | "DcepWrongStreamParity"
    | "DeadLock"
    | "DecompressedSizeMismatch"
    | "DetectingNetworkConfigurationFailed"
    | "DeviceBusy"
    | "DeviceError"
    | "DhtAddressConflict"
    | "DhtAnnounceMissing"
    | "DhtAnnounceTimeout"
    | "DhtClockBackwards"
    | "DhtIdentityConflict"
    | "DhtIdentityNotUpdated"
    | "DhtItemSequenceExhausted"
    | "DhtItemStoreFull"
    | "DhtListenerSnapshotStale"
    | "DhtNoReply"
    | "DhtNodeNotFound"
    | "DhtPacketTooLarge"
    | "DhtPeerHashFull"
    | "DhtPeerNotFound"
    | "DhtPeerStoreFull"
    | "DhtRelayNotConverged"
    | "DhtRoutesNotConverged"
    | "DhtRoutingCapacity"
    | "DhtStateDuplicateFamily"
    | "DhtStateNotPublished"
    | "DhtTimerOverflow"
    | "DhtTokenTooLarge"
    | "DhtTransactionCollision"
    | "DhtTransactionExhausted"
    | "DhtWithheldReplyNotObserved"
    | "DhtWrongAddressFamily"
    | "DictionaryIdFlagUnsupported"
    | "DirNotEmpty"
    | "DisabledExtension"
    | "DiscoveryAddressFamilyUnsupported"
    | "DiskQuota"
    | "DistinctPortsRequired"
    | "DivisionByZero"
    | "DownloadFailed"
    | "DtlsAliasedBuffer"
    | "DtlsApplicationMismatch"
    | "DtlsAuthenticationFailed"
    | "DtlsCanceled"
    | "DtlsCertificateLimit"
    | "DtlsCertificateRequired"
    | "DtlsClientAuthenticationRequired"
    | "DtlsClosed"
    | "DtlsClosedDuringHandshake"
    | "DtlsConflictingFragment"
    | "DtlsCookieLimit"
    | "DtlsDatagramTooLarge"
    | "DtlsDuplicateExtension"
    | "DtlsEmptyFlight"
    | "DtlsEmptyFragment"
    | "DtlsExtendedMasterSecretRequired"
    | "DtlsExtensionLimit"
    | "DtlsFingerprintMismatch"
    | "DtlsFinishedMismatch"
    | "DtlsFlightBusy"
    | "DtlsFlightBytesFull"
    | "DtlsFlightItemsFull"
    | "DtlsFlightNotStarted"
    | "DtlsFlightRetryLimit"
    | "DtlsHandshakeMessageLimit"
    | "DtlsHandshakeSequenceLimit"
    | "DtlsHandshakeTimeout"
    | "DtlsHandshakeTooLarge"
    | "DtlsInvalidAlert"
    | "DtlsInvalidCcs"
    | "DtlsInvalidContentType"
    | "DtlsInvalidCookie"
    | "DtlsInvalidDeadline"
    | "DtlsInvalidFingerprint"
    | "DtlsInvalidFragment"
    | "DtlsInvalidHandshake"
    | "DtlsInvalidIdentityTime"
    | "DtlsInvalidKeyShare"
    | "DtlsInvalidMtu"
    | "DtlsInvalidRecord"
    | "DtlsInvalidRole"
    | "DtlsInvalidSignature"
    | "DtlsKdfLimit"
    | "DtlsMissingApplication"
    | "DtlsNoBorrow"
    | "DtlsNotConnected"
    | "DtlsPeerAlert"
    | "DtlsProbeTimeout"
    | "DtlsRecordTooLarge"
    | "DtlsRecordsFull"
    | "DtlsRenegotiationUnsupported"
    | "DtlsReplayDuplicate"
    | "DtlsReplayTooOld"
    | "DtlsSecretsNotErased"
    | "DtlsSequenceExhausted"
    | "DtlsTrailingRecord"
    | "DtlsTranscriptLimit"
    | "DtlsTruncatedHandshake"
    | "DtlsTruncatedRecord"
    | "DtlsUnencryptedApplication"
    | "DtlsUnexpectedHandshake"
    | "DtlsUnexpectedProtection"
    | "DtlsUnexpectedRecord"
    | "DtlsUnsupportedAlpn"
    | "DtlsUnsupportedCertificate"
    | "DtlsUnsupportedExtension"
    | "DtlsUnsupportedFingerprint"
    | "DtlsUnsupportedGroup"
    | "DtlsUnsupportedHandshake"
    | "DtlsUnsupportedNegotiation"
    | "DtlsUnsupportedSignature"
    | "DtlsUnsupportedVersion"
    | "DtlsWrongEpoch"
    | "DuplexProgressStalled"
    | "DuplicateConnection"
    | "DuplicateExtensionId"
    | "DuplicateHeader"
    | "DuplicateIpFilterConnection"
    | "DuplicateLsdHeader"
    | "DuplicatePeer"
    | "DuplicatePiece"
    | "DuplicateRequest"
    | "DuplicateSack"
    | "DuplicateSoapField"
    | "DuplicateUpload"
    | "DwordNotFound"
    | "DynamicSelectionUnsupported"
    | "EOF"
    | "ElementNotFound"
    | "ElfHashTableNotFound"
    | "ElfStringSectionNotFound"
    | "ElfSymSectionNotFound"
    | "EmptyCertificate"
    | "EmptyPayload"
    | "EmptyPem"
    | "EmptyPiece"
    | "EmptyPieceSlot"
    | "EncryptedPrivateKeyUnsupported"
    | "EncryptionDisabled"
    | "EncryptionStateLost"
    | "EndOfFile"
    | "EndOfMedia"
    | "EntriesNotInRange"
    | "EntriesNotPowerOfTwo"
    | "EntriesZero"
    | "EntropyUnavailable"
    | "EnvironmentVariableMissing"
    | "Error"
    | "EvenModulus"
    | "EventNotFound"
    | "EventNotSupported"
    | "EventRequiresUnsupportedCpuFeature"
    | "ExceededMaxDepth"
    | "ExecNotSupported"
    | "ExitCodeFailure"
    | "Expected"
    | "ExpectedDial"
    | "ExpectedEncryption"
    | "ExpectedError"
    | "ExpectedInitiatorPortTargetPort"
    | "ExpectedLoadPathOrWriteTorrentSavePathOutput"
    | "ExpectedLsdPacketMissing"
    | "ExpectedRc4"
    | "ExpectedRoleAddressHashRootCertKeyNamePayloadDirection"
    | "ExpectedRoleAddressInfohashPayloadDirection"
    | "ExpectedRoundtripInputOutputOrWriteOutput"
    | "ExpectedSecondSurrogateHalf"
    | "ExpectedSend"
    | "ExpectedTimeout"
    | "ExpectedTlsRelay"
    | "Expired"
    | "ExposedCompleteSeed"
    | "ExtensionsUnsupported"
    | "FailedButCacheIntact"
    | "FailedTest"
    | "FastNegotiationStarted"
    | "FastOpenAlreadyInProgress"
    | "FastRecoveryStalled"
    | "FastSetExhausted"
    | "FieldInAttrNeedsZeroing"
    | "FileBusy"
    | "FileDescriptorInBadState"
    | "FileDescriptorInvalid"
    | "FileDescriptorNotASocket"
    | "FileLocksUnsupported"
    | "FilePolicyRequired"
    | "FileSystem"
    | "FileSystemFailure"
    | "FileTooBig"
    | "FilesAlreadyRegistered"
    | "FilesEmpty"
    | "FilesNotRegistered"
    | "FilterAdmittedUnsolicitedSyn"
    | "FilteredSynNotObserved"
    | "FixtureActionUnsupported"
    | "FixtureAllocationMissing"
    | "FixtureAllocationsFull"
    | "FixtureDataMissing"
    | "FixtureFrameBudget"
    | "FixtureHeaderBudget"
    | "FixtureInvalidAnswer"
    | "FixtureInvalidIdentity"
    | "FixtureInvalidKey"
    | "FixtureInvalidLifetime"
    | "FixtureInvalidMessage"
    | "FixtureInvalidOffers"
    | "FixtureMessageTooLarge"
    | "FixtureMissingIdentity"
    | "FixtureMissingKey"
    | "FixtureOpcodeUnsupported"
    | "FixturePeerChanged"
    | "FixturePeerMissing"
    | "FixturePermissionMissing"
    | "FixturePermissionsFull"
    | "FixtureRegistrationTimeout"
    | "FixtureStunClass"
    | "FixtureUnexpectedClass"
    | "FixtureUnexpectedIndication"
    | "FixtureUnmaskedFrame"
    | "FixtureUnsupportedMethod"
    | "Foo"
    | "FragmentUnsupported"
    | "FragmentedSoapField"
    | "FrameBudgetExceeded"
    | "FrameTooLarge"
    | "GLibCNotFound"
    | "GatewayDiscoveryUnsupported"
    | "GatewayNotFound"
    | "GatherAddressFamily"
    | "GatherAliasedInput"
    | "GatherClosed"
    | "GatherDuplicateAddress"
    | "GatherDuplicateError"
    | "GatherFinished"
    | "GatherInvalidError"
    | "GatherInvalidSocket"
    | "GatherInvalidTimeout"
    | "GatherMissingAddress"
    | "GatherMissingError"
    | "GatherNotMapped"
    | "GatherPacketsFull"
    | "GatherServerRejected"
    | "GatherTimeout"
    | "GatherUnexpectedClass"
    | "GatherUnknownAttribute"
    | "GatherUnknownTransaction"
    | "GatherWrongSource"
    | "HandoffFull"
    | "HandoffRefused"
    | "HandoffUnavailable"
    | "HandshakeTooLarge"
    | "HardwareFailure"
    | "HashUnavailable"
    | "HelperBusy"
    | "HolepunchUnsupported"
    | "HttpChunkInvalid"
    | "HttpChunkTruncated"
    | "HttpConnectionClosing"
    | "HttpConnectionHeaderUnsupported"
    | "HttpContentDecodingFailed"
    | "HttpDecodedBodyTooLarge"
    | "HttpError"
    | "HttpExpectationFailed"
    | "HttpHeaderContinuationsUnsupported"
    | "HttpHeadersInvalid"
    | "HttpHeadersOversize"
    | "HttpRedirectLocationInvalid"
    | "HttpRedirectLocationMissing"
    | "HttpRedirectLocationOversize"
    | "HttpRequestTruncated"
    | "HttpTransferEncodingUnsupported"
    | "HuffmanTreeIncomplete"
    | "HybridLost"
    | "I2pCompactPeersInvalid"
    | "I2pDestinationCertificateUnsupported"
    | "I2pDestinationCryptoTypeUnsupported"
    | "I2pDestinationLengthMismatch"
    | "I2pDestinationSignatureTypeUnsupported"
    | "I2pDestinationTooLarge"
    | "I2pDestinationTooShort"
    | "I2pInvalidAddress"
    | "I2pInvalidBase32"
    | "I2pInvalidBase64"
    | "IceActionsFull"
    | "IceAliasedBuffer"
    | "IceCanceled"
    | "IceCandidateSocketConflict"
    | "IceCandidatesFrozen"
    | "IceConsentExpired"
    | "IceConsentNotEstablished"
    | "IceConsentRevoked"
    | "IceCounterExhausted"
    | "IceDuplicateAttribute"
    | "IceFoundationsFull"
    | "IceGenerationExhausted"
    | "IceInvalidBase"
    | "IceInvalidCredentials"
    | "IceInvalidErrorCode"
    | "IceInvalidFoundation"
    | "IceInvalidNomination"
    | "IceInvalidPriority"
    | "IceInvalidResponse"
    | "IceInvalidRole"
    | "IceInvalidTimeout"
    | "IceLocalCandidatesFull"
    | "IceMissingPriority"
    | "IcePacketsFull"
    | "IcePairsFull"
    | "IceRemoteCandidatesFull"
    | "IceRenominationUnsupported"
    | "IceResponsesFull"
    | "IceRestartCredentialsRequired"
    | "IceTimeout"
    | "IceUnexpectedClass"
    | "IceUnknownAttribute"
    | "IceUnknownTransaction"
    | "IceWrongMappedFamily"
    | "IceWrongSource"
    | "IceWrongUsername"
    | "IcmpError"
    | "IdentityElement"
    | "IncompatibleRegisterSize"
    | "IncompatibleVersion"
    | "Incomplete"
    | "IncompleteExpressionContext"
    | "IncompleteHuffmanTree"
    | "InfoNotDictionary"
    | "InitialPayloadTooLarge"
    | "InitiatorSynNotObserved"
    | "InnerCarriageReturn"
    | "InodeMountFail"
    | "InputBufferUndersize"
    | "InstallationNotFound"
    | "InsufficientEntropy"
    | "InterfaceEnumerationUnsupported"
    | "InterfaceNotFound"
    | "Interrupted"
    | "Invalid"
    | "InvalidAbbrevId"
    | "InvalidAbiVersion"
    | "InvalidAck"
    | "InvalidAnnounceList"
    | "InvalidAnnounceUrl"
    | "InvalidArg0"
    | "InvalidArguments"
    | "InvalidArrayElement"
    | "InvalidAttempts"
    | "InvalidAuthority"
    | "InvalidAvailability"
    | "InvalidAvailabilityCount"
    | "InvalidBase"
    | "InvalidBase64Character"
    | "InvalidBase64Padding"
    | "InvalidBatchScriptArg"
    | "InvalidBitStream"
    | "InvalidBitString"
    | "InvalidBitmap"
    | "InvalidBlockIndex"
    | "InvalidBlockRange"
    | "InvalidBlockState"
    | "InvalidBlockType"
    | "InvalidBool"
    | "InvalidBridgeCapacity"
    | "InvalidBuildIdStyle"
    | "InvalidCFAOpcode"
    | "InvalidCandidateAccepted"
    | "InvalidCertificateEncoding"
    | "InvalidChar"
    | "InvalidCharacter"
    | "InvalidClientCode"
    | "InvalidClock"
    | "InvalidCode"
    | "InvalidCodepoint"
    | "InvalidCompactPeers"
    | "InvalidCompressedSection"
    | "InvalidContentLength"
    | "InvalidContributors"
    | "InvalidCredentials"
    | "InvalidCryptoSelection"
    | "InvalidDatagram"
    | "InvalidDebugDirectory"
    | "InvalidDebugInfo"
    | "InvalidDepFile"
    | "InvalidDescription"
    | "InvalidDhtAddress"
    | "InvalidDhtArgument"
    | "InvalidDhtBucketIndex"
    | "InvalidDhtContacts"
    | "InvalidDhtNodeIndex"
    | "InvalidDhtPeers"
    | "InvalidDhtResponse"
    | "InvalidDhtSamples"
    | "InvalidDhtScrape"
    | "InvalidDhtToken"
    | "InvalidDhtTransaction"
    | "InvalidDirection"
    | "InvalidDiscoveryState"
    | "InvalidDnsAAAARecord"
    | "InvalidDnsARecord"
    | "InvalidDnsCnameRecord"
    | "InvalidDnsPacket"
    | "InvalidDontHave"
    | "InvalidDwarf"
    | "InvalidDynamicBlockHeader"
    | "InvalidElfClass"
    | "InvalidElfEndian"
    | "InvalidElfFile"
    | "InvalidElfMagic"
    | "InvalidElfVersion"
    | "InvalidEncoding"
    | "InvalidEnd"
    | "InvalidEndBlock"
    | "InvalidEndpoint"
    | "InvalidEntropy"
    | "InvalidEnumTag"
    | "InvalidExe"
    | "InvalidExpression"
    | "InvalidExtensionId"
    | "InvalidExternalIp"
    | "InvalidFastSet"
    | "InvalidFileDescriptor"
    | "InvalidFileName"
    | "InvalidFileSelection"
    | "InvalidFixture"
    | "InvalidFrameBase"
    | "InvalidFrameLength"
    | "InvalidFuzzInput"
    | "InvalidFuzzOperation"
    | "InvalidGnuLibCVersion"
    | "InvalidGreeting"
    | "InvalidHave"
    | "InvalidHeader"
    | "InvalidHelper"
    | "InvalidHostname"
    | "InvalidIdentity"
    | "InvalidInfoEncoding"
    | "InvalidInfohash"
    | "InvalidInput"
    | "InvalidIntegralTypeSize"
    | "InvalidInterested"
    | "InvalidInterval"
    | "InvalidIpAddress"
    | "InvalidIpFilterLease"
    | "InvalidIpFilterPrefix"
    | "InvalidIpOverride"
    | "InvalidKeyUsage"
    | "InvalidLanguage"
    | "InvalidLayout"
    | "InvalidListenPort"
    | "InvalidLiteral"
    | "InvalidLsdCapacity"
    | "InvalidLsdHeader"
    | "InvalidLsdHost"
    | "InvalidLsdInfoHash"
    | "InvalidLsdPort"
    | "InvalidLsdRequest"
    | "InvalidMachO"
    | "InvalidMachine"
    | "InvalidMagic"
    | "InvalidMatch"
    | "InvalidMessage"
    | "InvalidMode"
    | "InvalidName"
    | "InvalidNameServer"
    | "InvalidNetlinkMessage"
    | "InvalidNotInterested"
    | "InvalidObfuscationVector"
    | "InvalidObfuscationWindow"
    | "InvalidOpcode"
    | "InvalidOperand"
    | "InvalidOperatingSystemVersion"
    | "InvalidOperation"
    | "InvalidOption"
    | "InvalidOwner"
    | "InvalidPEHeader"
    | "InvalidPEMagic"
    | "InvalidPacketType"
    | "InvalidPadding"
    | "InvalidPayload"
    | "InvalidPeer"
    | "InvalidPeerCounts"
    | "InvalidPeerIndex"
    | "InvalidPeerSlot"
    | "InvalidPeers"
    | "InvalidPem"
    | "InvalidPieceLease"
    | "InvalidPieceSlot"
    | "InvalidPkgConfigOutput"
    | "InvalidPollInterval"
    | "InvalidPoolCapacity"
    | "InvalidPortMappingSettings"
    | "InvalidPriority"
    | "InvalidPriorityWindow"
    | "InvalidPrivateKey"
    | "InvalidProcessGroupId"
    | "InvalidProgram"
    | "InvalidProtocolOption"
    | "InvalidQuery"
    | "InvalidRangeCode"
    | "InvalidRateRequest"
    | "InvalidRecord"
    | "InvalidRecordId"
    | "InvalidRegister"
    | "InvalidRelay"
    | "InvalidRelayOrigin"
    | "InvalidReply"
    | "InvalidRequest"
    | "InvalidReserved"
    | "InvalidRole"
    | "InvalidRouteTable"
    | "InvalidRsaExponent"
    | "InvalidSackLength"
    | "InvalidSecret"
    | "InvalidShareTarget"
    | "InvalidShortName"
    | "InvalidSignature"
    | "InvalidSlotIndex"
    | "InvalidSoapAction"
    | "InvalidSoapField"
    | "InvalidSocket"
    | "InvalidSsdp"
    | "InvalidStreamDirectory"
    | "InvalidStreamRoute"
    | "InvalidStrtabSize"
    | "InvalidSubExpression"
    | "InvalidSwarmSettings"
    | "InvalidSwarmState"
    | "InvalidSyscall"
    | "InvalidSyscallParameters"
    | "InvalidTarget"
    | "InvalidTestCase"
    | "InvalidTestMode"
    | "InvalidThread"
    | "InvalidTickInterval"
    | "InvalidTime"
    | "InvalidTopic"
    | "InvalidTopicMessage"
    | "InvalidTrackerId"
    | "InvalidTrackerPacket"
    | "InvalidTrackerPolicy"
    | "InvalidTrackerResponse"
    | "InvalidTrackerTimeout"
    | "InvalidTransportOption"
    | "InvalidTransportState"
    | "InvalidTypeLength"
    | "InvalidUpgradeAccepted"
    | "InvalidUrlTemplate"
    | "InvalidUserAgent"
    | "InvalidUserId"
    | "InvalidUtf8"
    | "InvalidUtpDirection"
    | "InvalidUtpMuxCapacity"
    | "InvalidUtpMuxRegion"
    | "InvalidUtpSettings"
    | "InvalidVerificationConstant"
    | "InvalidVersion"
    | "InvalidVersionDigit"
    | "InvalidWorkerCount"
    | "InvalidWorkerIndex"
    | "InvalidWtf8"
    | "InvalidXmlComment"
    | "InvalidXmlDeclaration"
    | "InvalidZeroconfAddresses"
    | "InvalidZeroconfHashes"
    | "InvalidZeroconfHost"
    | "InvalidZeroconfInstance"
    | "IpAddressBanned"
    | "IpAddressConflict"
    | "IpFilterStorageTooSmall"
    | "IsDir"
    | "ItBroke"
    | "IterativeHashDidNotMatchDirect"
    | "IterativeHashWasNotIdempotent"
    | "KeyMismatch"
    | "KeyNotFound"
    | "LargeValue"
    | "LazyDependencyNeeded"
    | "LengthMismatch"
    | "LibCInstallationMissingCcDir"
    | "LibCInstallationMissingCrtDir"
    | "LibCKernel32LibNotFound"
    | "LibCRuntimeNotFound"
    | "LibCStdLibHeaderNotFound"
    | "LimitTooBig"
    | "LinkQuotaExceeded"
    | "LoadError"
    | "LocalDiscoveryAddressNotExternal"
    | "LocalDiscoveryDisabled"
    | "LocalDiscoveryPhaseInvalid"
    | "LocationTooLong"
    | "LockViolation"
    | "LockedMemoryLimitExceeded"
    | "LoopbackRequired"
    | "LsdAnnouncementMissing"
    | "LsdCookieTooLarge"
    | "LsdServiceDeadline"
    | "LsdServiceFailed"
    | "MadviseUnavailable"
    | "Malformed"
    | "MalformedAccuracyLog"
    | "MalformedBlock"
    | "MalformedCompressedBlock"
    | "MalformedFrame"
    | "MalformedFseBits"
    | "MalformedFseTable"
    | "MalformedHuffmanTree"
    | "MalformedLiteralsHeader"
    | "MalformedLiteralsLength"
    | "MalformedLiteralsSection"
    | "MalformedSequence"
    | "MapTypeOrAttrInvalid"
    | "MarkAlreadyExists"
    | "MaxDepth"
    | "MediaChanged"
    | "MemoryLeakDetected"
    | "MemoryMappingNotSupported"
    | "MessageKindMismatch"
    | "MessageOversize"
    | "MessageTooLong"
    | "MetadataTooLarge"
    | "MincoreUnavailable"
    | "MissingArguments"
    | "MissingCoffSection"
    | "MissingConsensus"
    | "MissingData"
    | "MissingDebugInfo"
    | "MissingDhtArgument"
    | "MissingDynamicLinkingInformation"
    | "MissingEndCertificateMarker"
    | "MissingEndOfBlockCode"
    | "MissingExtensionHandshake"
    | "MissingFin"
    | "MissingFinAck"
    | "MissingFinalNewline"
    | "MissingIdentity"
    | "MissingInitialAvailability"
    | "MissingListenerAddress"
    | "MissingLocation"
    | "MissingLsdHost"
    | "MissingLsdInfoHash"
    | "MissingLsdPort"
    | "MissingMaskBit"
    | "MissingMessage"
    | "MissingObservation"
    | "MissingOperatingSystem"
    | "MissingPEHeader"
    | "MissingPassiveFin"
    | "MissingPrefix"
    | "MissingReadOnly"
    | "MissingReadonly"
    | "MissingReply"
    | "MissingStartBit"
    | "MissingStringTable"
    | "MissingTarget"
    | "MissingTopic"
    | "MissingTorrentPath"
    | "ModulusTooSmall"
    | "MsvcLibDirNotFound"
    | "NameNotFound"
    | "NameServerFailure"
    | "NameTooLong"
    | "NegativeDenominator"
    | "NegativeIntoUnsigned"
    | "NestedService"
    | "NestedSoapField"
    | "NetlinkDumpTooLarge"
    | "NetlinkRequestRejected"
    | "NetworkNotFound"
    | "NoAddressReturned"
    | "NoBufferSelected"
    | "NoDevice"
    | "NoLease"
    | "NoLongNames"
    | "NoMapping"
    | "NoMedia"
    | "NoNameServers"
    | "NoRequests"
    | "NoStrtab"
    | "NoSymtab"
    | "NonCanonical"
    | "NonResizable"
    | "NondeterministicMemoryUsage"
    | "NotADword"
    | "NotAPgrpMember"
    | "NotAString"
    | "NotATerminal"
    | "NotAssociatedWithFileSystem"
    | "NotDir"
    | "NotDynamicLibrary"
    | "NotElfFile"
    | "NotFound"
    | "NotInterested"
    | "NotLink"
    | "NotNtPath"
    | "NotOpenForReading"
    | "NotOpenForWriting"
    | "NotReady"
    | "NotSearchDescription"
    | "NotSquare"
    | "NotStarted"
    | "NotTerminalDevice"
    | "NotTopicQuery"
    | "NotXzStream"
    | "NotZeroconfQuery"
    | "NotZeroconfResponse"
    | "NullExponent"
    | "OSVersionDetectionFail"
    | "OctalOverflow"
    | "OpcodeNotSupported"
    | "OperationUnsupported"
    | "OptionUnsupported"
    | "OutOfResources"
    | "OutputBufferUndersize"
    | "OutputTooLong"
    | "OverheadTooLarge"
    | "OverlargeFooter"
    | "OversubscribedHuffmanTree"
    | "OwnDhtNode"
    | "PR_MPX_ENABLE_MANAGEMENT"
    | "PacketBudgetExhausted"
    | "PacketTooLarge"
    | "PaddingTooLarge"
    | "ParamsOutsideAccessibleAddressSpace"
    | "ParseError"
    | "ParseFailed"
    | "ParseZon"
    | "PasswordVerificationFailed"
    | "PathExceedsLimit"
    | "PathMtuRestoreFailed"
    | "PathMtuSocketOption"
    | "PathMtuUnsupported"
    | "PathNotFound"
    | "PaxInvalidAttributeEnd"
    | "PaxNullInKeyword"
    | "PaxNullInValue"
    | "PaxSizeAttrOverflow"
    | "PayloadMismatch"
    | "PayloadTooLarge"
    | "PcpVersionUnsupported"
    | "PeerBanned"
    | "PeerBusy"
    | "PeerCapacity"
    | "PeerChoking"
    | "PeerDiscoveryUnsupported"
    | "PeerEvicted"
    | "PeerIdMismatch"
    | "PeerSlotBusy"
    | "PeerSlotIdle"
    | "PeriodicLossProgressStalled"
    | "PermissionDenied"
    | "PexConflictingPeer"
    | "PexDuplicatePeer"
    | "PexInvalidAddress"
    | "PexInvalidContacts"
    | "PexInvalidField"
    | "PexInvalidFlags"
    | "PexInvalidIndex"
    | "PexMessageTooLarge"
    | "PieceAlreadyDownloading"
    | "PieceAlreadyVerified"
    | "PieceIncomplete"
    | "PieceNotDownloading"
    | "PieceNotVerified"
    | "PieceUnavailable"
    | "PieceWindowFull"
    | "PipeBusy"
    | "PlainInfoHashForbidden"
    | "PlaintextOnWire"
    | "PortMappingNotRunning"
    | "PortMappingProbeTimeout"
    | "PortMappingProviderFailed"
    | "PortUnreachable"
    | "PrefixTooLarge"
    | "PrivateKeyMissing"
    | "PrivateKeyPublicMismatch"
    | "PrivateTorrent"
    | "ProcessAlreadyExec"
    | "ProcessFdQuotaExceeded"
    | "ProcessNotFound"
    | "ProcessOrphaned"
    | "ProcessResources"
    | "ProcessTerminated"
    | "ProhibitedTopicQuery"
    | "PromotionTimeout"
    | "ProtocolError"
    | "ProtocolFailure"
    | "ProtocolUnreachable"
    | "ProtocolUnsupportedByAddressFamily"
    | "ProtocolUnsupportedBySystem"
    | "ProxyHostnameUnresolved"
    | "ProxyRefused"
    | "ProxyRelayBusy"
    | "ProxyRequired"
    | "PublisherKeyMismatch"
    | "QueryTooLarge"
    | "QuestionMismatch"
    | "ReachedMaxEntries"
    | "ReadFailed"
    | "ReadOnlyFileSystem"
    | "RedirectRequiresResend"
    | "ReferralCycle"
    | "RejectionSamplingFailed"
    | "RelativeShebang"
    | "RelayAddressRequiresResolution"
    | "RelayEncodingFailed"
    | "RelayHostnameSource"
    | "RelayIdle"
    | "RelayOriginsFull"
    | "RepeatModeFirst"
    | "RequestTooLarge"
    | "RequestsFull"
    | "ReservedBitSet"
    | "ReservedBlock"
    | "ResolvConfParseFailed"
    | "ResourceLimitReached"
    | "ResponderInitialUnsupported"
    | "ResumeBitfieldRequiresResume"
    | "RingShuttingDown"
    | "RingShuttingDownOrAlreadyRegisteringFiles"
    | "RouteTableTooLarge"
    | "RouteTableUnavailable"
    | "RouteUnavailable"
    | "RsaPrivateKeyInconsistent"
    | "RsaPrivateKeyInvalid"
    | "RsaSignatureFault"
    | "RtcActionBudget"
    | "RtcAliasedBuffer"
    | "RtcBinaryRequired"
    | "RtcCanceled"
    | "RtcCanceledDataNotCleared"
    | "RtcChannelNotOpen"
    | "RtcChannelUnsupported"
    | "RtcClockMismatch"
    | "RtcClockUnsupported"
    | "RtcClosed"
    | "RtcDatagramBudget"
    | "RtcDatagramTooLarge"
    | "RtcDeadlineExtended"
    | "RtcDeadlineMismatch"
    | "RtcDeadlineRequired"
    | "RtcDiscoveryNotAnnounced"
    | "RtcDiscoveryNotConnected"
    | "RtcDownloadActionUnsupported"
    | "RtcDrainBudget"
    | "RtcDuplicateCancellation"
    | "RtcDuplicateSmallMessage"
    | "RtcEmptyDatagram"
    | "RtcEstablishBudget"
    | "RtcHandshakeNotConsumed"
    | "RtcHandshakeOutputMissing"
    | "RtcIceNotReady"
    | "RtcInspectExpectedDcep"
    | "RtcInspectExpectedInit"
    | "RtcInspectLimit"
    | "RtcInvalidConsumption"
    | "RtcInvalidDatagramBudget"
    | "RtcInvalidMessageLimit"
    | "RtcInvalidStream"
    | "RtcLocalBaseMissing"
    | "RtcLocalCandidateUnsupported"
    | "RtcLocalFingerprintMismatch"
    | "RtcLocalIceLiteUnsupported"
    | "RtcMessageTooLarge"
    | "RtcMissingSmallMessages"
    | "RtcNoBorrow"
    | "RtcPeerNotNegotiated"
    | "RtcPeerNotOffered"
    | "RtcPeerStarted"
    | "RtcProbeTimeout"
    | "RtcReceiveTooLarge"
    | "RtcReceiveWindowMismatch"
    | "RtcReceiveWrongStream"
    | "RtcRecordsFull"
    | "RtcReflexiveFamily"
    | "RtcRelayFamily"
    | "RtcResetDenied"
    | "RtcResetNotNegotiated"
    | "RtcResetUnsupported"
    | "RtcSctpChunkUnsupported"
    | "RtcSctpMtuUnsupported"
    | "RtcSelfPeer"
    | "RtcSendExpired"
    | "RtcSenderNotReady"
    | "RtcServerCookieRequired"
    | "RtcSocketUnbound"
    | "RtcSocketUnsupported"
    | "RtcStoreEmpty"
    | "RtcStoreRange"
    | "RtcStreamReadBudget"
    | "RtcTrackerClosed"
    | "RtcTrackerDisabled"
    | "RtcTrackerEndpointMismatch"
    | "RtcTrackerMessageBudget"
    | "RtcTrackerNotAnswered"
    | "RtcTrackerNotOffering"
    | "RtcTrackerNotWaiting"
    | "RtcTrackerOriginRejected"
    | "RtcTrackerProxyRequired"
    | "RtcTrackerRejectBudget"
    | "RtcTrackerRejected"
    | "RtcTrackerRequired"
    | "RtcTrackerScopeUnsupported"
    | "RtcTrackerUnavailable"
    | "RtcTrackerUnexpectedAnswer"
    | "RtcTrackerUnexpectedOffer"
    | "RtcUnexpectedChannel"
    | "RtcUnexpectedReceiveMessage"
    | "RtcUnexpectedSctpChunk"
    | "RtcUnexpectedServerCookie"
    | "RtcUnreachableBudget"
    | "RtcUnsupportedDatagram"
    | "SamAlreadyAccepting"
    | "SamCantReachPeer"
    | "SamConnectionClosed"
    | "SamDuplicatedDestination"
    | "SamDuplicatedId"
    | "SamEmptyLine"
    | "SamI2pError"
    | "SamInvalidId"
    | "SamInvalidKey"
    | "SamInvalidLine"
    | "SamInvalidOption"
    | "SamInvalidToken"
    | "SamKeyNotFound"
    | "SamLineTooLong"
    | "SamMissingField"
    | "SamMissingResult"
    | "SamNoVersion"
    | "SamPeerNotFound"
    | "SamTimeout"
    | "SamTooManyFields"
    | "SamUnexpectedReply"
    | "SamUnknownResult"
    | "SamVersionMismatch"
    | "SampleMaxStackOverflow"
    | "SampleStackNotSupported"
    | "SctpAbortReasonTooLarge"
    | "SctpAckBlocksFull"
    | "SctpAckUnsent"
    | "SctpAddressParameterForbidden"
    | "SctpAliasedBuffer"
    | "SctpAmbiguousTsn"
    | "SctpBorrowBusy"
    | "SctpCanceled"
    | "SctpChunksFull"
    | "SctpClockOverflow"
    | "SctpClockWentBackwards"
    | "SctpClosed"
    | "SctpCookieFromFuture"
    | "SctpCookieWrongBinding"
    | "SctpCookieWrongEndpoint"
    | "SctpDuplicateParameter"
    | "SctpEmptyData"
    | "SctpEmptyPacket"
    | "SctpFragmentConflict"
    | "SctpFragmentTooLarge"
    | "SctpHandshakeTimeout"
    | "SctpInvalidAckIndex"
    | "SctpInvalidBundle"
    | "SctpInvalidChecksum"
    | "SctpInvalidCookie"
    | "SctpInvalidDataFlags"
    | "SctpInvalidGap"
    | "SctpInvalidGeneration"
    | "SctpInvalidInitiateTag"
    | "SctpInvalidLength"
    | "SctpInvalidMtu"
    | "SctpInvalidParameter"
    | "SctpInvalidPort"
    | "SctpInvalidReceiverWindow"
    | "SctpInvalidStream"
    | "SctpInvalidStreamCount"
    | "SctpInvalidStreamSequence"
    | "SctpInvalidTimeout"
    | "SctpLoanExhausted"
    | "SctpMessageTooLarge"
    | "SctpMissingCookie"
    | "SctpNoBorrow"
    | "SctpNoPendingReset"
    | "SctpNotEstablished"
    | "SctpOutputBusy"
    | "SctpPacketTooLarge"
    | "SctpPacketsExhausted"
    | "SctpParametersFull"
    | "SctpParametersTooLarge"
    | "SctpPeerAborted"
    | "SctpReceiveBudgetExhausted"
    | "SctpReportsFull"
    | "SctpResetAckUnsent"
    | "SctpResetBudgetExhausted"
    | "SctpResetBusy"
    | "SctpResetConflictingReplay"
    | "SctpResetDeadline"
    | "SctpResetDenied"
    | "SctpResetDuplicateStream"
    | "SctpResetEmpty"
    | "SctpResetInvalidCombination"
    | "SctpResetInvalidResult"
    | "SctpResetNotNegotiated"
    | "SctpResetPending"
    | "SctpResetRetriesExhausted"
    | "SctpResetTooLarge"
    | "SctpResetUnexpectedTsn"
    | "SctpResetUnknownParameter"
    | "SctpRestartUnsupported"
    | "SctpRetriesExhausted"
    | "SctpSendBudgetExhausted"
    | "SctpSendDeadline"
    | "SctpSendQueueFull"
    | "SctpShutdownBudgetExhausted"
    | "SctpShutdownDeadline"
    | "SctpShutdownRetriesExhausted"
    | "SctpStaleBorrow"
    | "SctpStaleCookie"
    | "SctpStaleCookieExhausted"
    | "SctpTruncated"
    | "SctpUnexpectedChunk"
    | "SctpWrongPort"
    | "SctpWrongResetMask"
    | "SctpWrongVerificationTag"
    | "SdpAddressResolutionRequired"
    | "SdpAliasedBuffer"
    | "SdpAnswerMidMismatch"
    | "SdpAnswerSetupInvalid"
    | "SdpBundleMismatch"
    | "SdpBundleUnsupported"
    | "SdpCandidateAfterEnd"
    | "SdpCandidateComponentUnsupported"
    | "SdpCandidateCredentialsMismatch"
    | "SdpCandidateIndex"
    | "SdpCandidateKindUnsupported"
    | "SdpCandidateTransportUnsupported"
    | "SdpCandidatesFull"
    | "SdpDuplicateAttribute"
    | "SdpHostRelatedAddress"
    | "SdpIceLitePairUnsupported"
    | "SdpInvalidAddress"
    | "SdpInvalidAttribute"
    | "SdpInvalidCandidate"
    | "SdpInvalidConnection"
    | "SdpInvalidHeader"
    | "SdpInvalidLine"
    | "SdpInvalidNumber"
    | "SdpInvalidTcpType"
    | "SdpInvalidText"
    | "SdpInvalidToken"
    | "SdpLineLimit"
    | "SdpLineSizeLimit"
    | "SdpMediaRejected"
    | "SdpMediaUnsupported"
    | "SdpMissingConnection"
    | "SdpMissingCredentials"
    | "SdpMissingFingerprint"
    | "SdpMissingMedia"
    | "SdpMissingMid"
    | "SdpMissingSctpPort"
    | "SdpMissingSession"
    | "SdpMissingSetup"
    | "SdpMissingTcpType"
    | "SdpMultipleMediaUnsupported"
    | "SdpNoCandidates"
    | "SdpOfferSetupUnsupported"
    | "SdpRelatedAddressMissing"
    | "SdpRelatedAddressUnsupported"
    | "SdpSetupUnsupported"
    | "SdpSizeLimit"
    | "SdpTokenLimit"
    | "SdpTooLarge"
    | "SdpTruncatedLine"
    | "SectionOversize"
    | "SecurityViolation"
    | "SeedClosed"
    | "SeedFailed"
    | "SeedNotReady"
    | "SequenceBufferUndersize"
    | "ServerError"
    | "SignalInterrupt"
    | "SignatureVerificationFailed"
    | "SizeTooSmall"
    | "SkipZigTest"
    | "SlotBusy"
    | "SocketCreationFailed"
    | "SocketModeUnsupported"
    | "SocketNotBound"
    | "SocketNotListening"
    | "SocketUnconnected"
    | "SourceLengthMismatch"
    | "SourceNotVerified"
    | "SourceRangeInvalid"
    | "SqrtOfNegativeNumber"
    | "SslCertificateInvalid"
    | "SslCertificateNotString"
    | "SslCertificateTooLarge"
    | "SslPeerRequired"
    | "SslTorrentDuplicate"
    | "SslTorrentNameEmpty"
    | "SslTorrentServerNameInvalid"
    | "SslTorrentServerNameMissing"
    | "SslTorrentTableFull"
    | "SslTorrentUnknown"
    | "StalePeer"
    | "StaleUtpHandle"
    | "StaticElfFile"
    | "StreamTooLong"
    | "Streaming"
    | "StringNotFound"
    | "StunAliasedInput"
    | "StunAttributesFull"
    | "StunDatagramTooLarge"
    | "StunDuplicateIntegrity"
    | "StunInvalidAddress"
    | "StunInvalidCookie"
    | "StunInvalidFingerprint"
    | "StunInvalidIntegrity"
    | "StunInvalidLength"
    | "StunInvalidType"
    | "StunKeyTooLong"
    | "StunMissingFingerprint"
    | "StunMissingIntegrity"
    | "StunMissingKey"
    | "StunReservedAttribute"
    | "StunScopedAddress"
    | "StunTruncated"
    | "StunUnsupportedIntegrity"
    | "StunUnsupportedMethod"
    | "SubmissionQueueEntryInvalid"
    | "SubmissionQueueFull"
    | "SuccessfulEndOfStream"
    | "SwallowedOutOfMemoryError"
    | "SymLinkLoop"
    | "SynchronizationFailed"
    | "SyntaxError"
    | "SystemCannotYield"
    | "SystemFdQuotaExceeded"
    | "SystemOutdated"
    | "TagNotFound"
    | "TarComponentsOutsideStrippedPrefix"
    | "TarHeader"
    | "TarHeaderChksum"
    | "TarHeadersTooBig"
    | "TarInsufficientBuffer"
    | "TarNumericValueNegative"
    | "TarNumericValueTooBig"
    | "TarUnsupportedHeader"
    | "TargetTooSmall"
    | "Test"
    | "TestAcceptMissing"
    | "TestAcceptorNotStarted"
    | "TestAckMissing"
    | "TestAlreadyAccepting"
    | "TestAnnounceTimeout"
    | "TestBadCommand"
    | "TestBadSource"
    | "TestBridgeFull"
    | "TestCachedPolicyNotReady"
    | "TestCancellationMissing"
    | "TestCancellationTimeout"
    | "TestClosePolicyMissing"
    | "TestCloseTimeout"
    | "TestClosedAfterConnect"
    | "TestConnectionTimeout"
    | "TestDeadlineMissing"
    | "TestDrainMissing"
    | "TestDtlsNotConnected"
    | "TestEchoMismatch"
    | "TestExpectedApproxEqAbs"
    | "TestExpectedApproxEqRel"
    | "TestExpectedCancellation"
    | "TestExpectedEndsWith"
    | "TestExpectedEqual"
    | "TestExpectedError"
    | "TestExpectedLiveValues"
    | "TestExpectedNonNull"
    | "TestExpectedPortMapping"
    | "TestExpectedRejection"
    | "TestExpectedStartsWith"
    | "TestExpectedWriteFailure"
    | "TestFailed"
    | "TestFinMissing"
    | "TestFixture"
    | "TestFramingDidNotProgress"
    | "TestGateTimeout"
    | "TestHandoffMissing"
    | "TestHandshakeNotEstablished"
    | "TestHandshakeTimeout"
    | "TestIceNotConnected"
    | "TestInboundMissing"
    | "TestLeecherMissing"
    | "TestMessageTimeout"
    | "TestMissingApplication"
    | "TestMissingFence"
    | "TestMissingPeerLease"
    | "TestMissingRetry"
    | "TestMissingStreamPlan"
    | "TestMissingStreamWork"
    | "TestMissingUpdate"
    | "TestMissingWork"
    | "TestNoDatagram"
    | "TestNoMessage"
    | "TestNoReflexive"
    | "TestNoSession"
    | "TestNothingPicked"
    | "TestPacingBlocked"
    | "TestPacketCapacity"
    | "TestPeerStatsNotPublished"
    | "TestPendingMissing"
    | "TestPolicyNotIdle"
    | "TestProofMissing"
    | "TestQueryMissing"
    | "TestReaderNotStarted"
    | "TestRelayNeverFailed"
    | "TestRelayStillBusy"
    | "TestResendStalled"
    | "TestRetryBlocked"
    | "TestRootMissing"
    | "TestSeedNotListening"
    | "TestSeedsNotConcurrent"
    | "TestStartTimeout"
    | "TestStopNotStarted"
    | "TestUnexpected"
    | "TestUnexpectedAcceptedPeer"
    | "TestUnexpectedEcho"
    | "TestUnexpectedError"
    | "TestUnexpectedHash"
    | "TestUnexpectedMessage"
    | "TestUnexpectedPacket"
    | "TestUnexpectedPayload"
    | "TestUnexpectedPiece"
    | "TestUnexpectedPolicyWork"
    | "TestUnexpectedProgress"
    | "TestUnexpectedRange"
    | "TestUnexpectedReconnect"
    | "TestUnexpectedRequest"
    | "TestUnexpectedResult"
    | "TestUnexpectedSuccess"
    | "TestUnknownRoot"
    | "TestUpdateMissing"
    | "TestWaiterMissing"
    | "TftpError"
    | "ThreadQuotaExceeded"
    | "TickerRunning"
    | "TimeoutTooBig"
    | "TlsAlert"
    | "TlsAlertAccessDenied"
    | "TlsAlertBadCertificate"
    | "TlsAlertBadCertificateStatusResponse"
    | "TlsAlertBadRecordMac"
    | "TlsAlertCertificateExpired"
    | "TlsAlertCertificateRequired"
    | "TlsAlertCertificateRevoked"
    | "TlsAlertCertificateUnknown"
    | "TlsAlertDecodeError"
    | "TlsAlertDecryptError"
    | "TlsAlertHandshakeFailure"
    | "TlsAlertIllegalParameter"
    | "TlsAlertInappropriateFallback"
    | "TlsAlertInsufficientSecurity"
    | "TlsAlertInternalError"
    | "TlsAlertMissingExtension"
    | "TlsAlertNoApplicationProtocol"
    | "TlsAlertProtocolVersion"
    | "TlsAlertRecordOverflow"
    | "TlsAlertUnexpectedMessage"
    | "TlsAlertUnknown"
    | "TlsAlertUnknownCa"
    | "TlsAlertUnknownPskIdentity"
    | "TlsAlertUnrecognizedName"
    | "TlsAlertUnsupportedCertificate"
    | "TlsAlertUnsupportedExtension"
    | "TlsBadEndValue"
    | "TlsBadLength"
    | "TlsBadRecordMac"
    | "TlsBadRsaSignatureBitCount"
    | "TlsBadSignatureScheme"
    | "TlsBadStartValue"
    | "TlsCertificateNotVerified"
    | "TlsCertificateRequired"
    | "TlsDecodeError"
    | "TlsDecryptError"
    | "TlsDecryptFailure"
    | "TlsHostnameMismatch"
    | "TlsIdentityKeyMismatch"
    | "TlsIllegalParameter"
    | "TlsInitializationFailed"
    | "TlsRecordOverflow"
    | "TlsSequenceOverflow"
    | "TlsUnknownServerName"
    | "TlsUnsupportedVersion"
    | "TooBig"
    | "TooManyAnnounces"
    | "TooManyAssociations"
    | "TooManyBannedPeers"
    | "TooManyBlocks"
    | "TooManyBreakpoints"
    | "TooManyCandidates"
    | "TooManyDhtSearches"
    | "TooManyExtensions"
    | "TooManyHeaders"
    | "TooManyHttpRedirects"
    | "TooManyInterfaces"
    | "TooManyLocalDataHints"
    | "TooManyLsdHeaders"
    | "TooManyParentDirs"
    | "TooManyRecords"
    | "TooManyResolvers"
    | "TooManyTopicRoutes"
    | "TooManyTorrents"
    | "TopicAlreadyPresent"
    | "TopicItemMismatch"
    | "TopicMessageTooLarge"
    | "TopicMismatch"
    | "TrackerAliasedBuffer"
    | "TrackerBlocked"
    | "TrackerClockOverflow"
    | "TrackerClockRegressed"
    | "TrackerClosed"
    | "TrackerCounterRegressed"
    | "TrackerDenied"
    | "TrackerEntryTimeout"
    | "TrackerEventBorrowed"
    | "TrackerExchangeInvalidMessage"
    | "TrackerLengthForgotten"
    | "TrackerNegotiationTimeout"
    | "TrackerNoEvent"
    | "TrackerNoOffer"
    | "TrackerNotSeeding"
    | "TrackerPolicyExcluded"
    | "TrackerPolicyTooLarge"
    | "TrackerRejected"
    | "TrackerSessionClosed"
    | "TrackerSessionStarted"
    | "TrackerSignalBudgetExceeded"
    | "TrailingData"
    | "TrailingLsdData"
    | "TrailingPemData"
    | "TransactionMismatch"
    | "TransferFailed"
    | "TransferNotFinished"
    | "TransportDeadline"
    | "TransportDisabled"
    | "TreelessLiteralsFirst"
    | "Truncated"
    | "TruncatedAccepted"
    | "TruncatedElfFile"
    | "TruncatedFrameAccepted"
    | "TruncatedHybridAccepted"
    | "TruncatedInfoAccepted"
    | "TruncatedIntegralType"
    | "TruncatedLsdPacket"
    | "TruncatedMessage"
    | "TruncatedPacket"
    | "TruncatedPem"
    | "TruncatedReplyAccepted"
    | "TruncatedResponse"
    | "TruncatedSdpAccepted"
    | "TunnelNotSupported"
    | "TurnAddressFamily"
    | "TurnAliasedInput"
    | "TurnAllocationExpired"
    | "TurnAllocationLost"
    | "TurnAuthenticationFailed"
    | "TurnChallengeLimit"
    | "TurnClosed"
    | "TurnClosing"
    | "TurnDuplicateAttribute"
    | "TurnIcmpUnsupported"
    | "TurnIndicationIntegrity"
    | "TurnInvalidError"
    | "TurnInvalidLifetime"
    | "TurnInvalidTimeout"
    | "TurnMissingAttribute"
    | "TurnNotAllocated"
    | "TurnNotAuthenticated"
    | "TurnNotChallenge"
    | "TurnPacketsFull"
    | "TurnPasswordNegotiationUnsupported"
    | "TurnPayloadMismatch"
    | "TurnPayloadTooLarge"
    | "TurnPermissionDenied"
    | "TurnPermissionExpired"
    | "TurnPermissionMissing"
    | "TurnPermissionsFull"
    | "TurnRealmChanged"
    | "TurnReleaseFailed"
    | "TurnReleaseTimeout"
    | "TurnReservedAttribute"
    | "TurnSequenceExhausted"
    | "TurnServerRejected"
    | "TurnTimeout"
    | "TurnUnexpectedChallenge"
    | "TurnUnexpectedClass"
    | "TurnUnknownAttribute"
    | "TurnUnknownTransaction"
    | "TurnUnsupportedMethod"
    | "TurnWrongPeer"
    | "TurnWrongSource"
    | "UdpUnsupported"
    | "UnableToCreateSymLink"
    | "UnableToOpenElfFile"
    | "UnableToSpawnCCompiler"
    | "UnalignedMemory"
    | "Underflow"
    | "Unexpected"
    | "UnexpectedAcknowledgement"
    | "UnexpectedAction"
    | "UnexpectedAdmission"
    | "UnexpectedAnswer"
    | "UnexpectedBody"
    | "UnexpectedCharacter"
    | "UnexpectedConnection"
    | "UnexpectedDestination"
    | "UnexpectedDhtMessage"
    | "UnexpectedDrop"
    | "UnexpectedElement"
    | "UnexpectedEndOfInput"
    | "UnexpectedEndOfLiteralStream"
    | "UnexpectedEndOfStream"
    | "UnexpectedEngineFailure"
    | "UnexpectedExtension"
    | "UnexpectedExtraField"
    | "UnexpectedFastExtension"
    | "UnexpectedFilename"
    | "UnexpectedLsdInterfaceAccepted"
    | "UnexpectedMessage"
    | "UnexpectedOffer"
    | "UnexpectedOpCode"
    | "UnexpectedPeer"
    | "UnexpectedPeerMessage"
    | "UnexpectedPiece"
    | "UnexpectedRecipient"
    | "UnexpectedReject"
    | "UnexpectedRelay"
    | "UnexpectedRemainder"
    | "UnexpectedRemapFailure"
    | "UnexpectedRendezvousCount"
    | "UnexpectedReply"
    | "UnexpectedRepresentation"
    | "UnexpectedRequest"
    | "UnexpectedSecondSurrogateHalf"
    | "UnexpectedSubgroup"
    | "UnexpectedSuccess"
    | "UnexpectedTarget"
    | "UnexpectedTestMode"
    | "UnexpectedTestResult"
    | "UnexpectedToken"
    | "UnexpectedTrackerSignal"
    | "UnexpectedTransferFailure"
    | "UnexpectedUploadResponse"
    | "UnhandledBigDirectoryStream"
    | "UnhelpfulFile"
    | "Unimplemented"
    | "UnimplementedExpressionCall"
    | "UnimplementedOpcode"
    | "UnimplementedTypeConversion"
    | "UnimplementedTypedComparison"
    | "UnimplementedUserOpcode"
    | "UnknownAddressType"
    | "UnknownApplicationBinaryInterface"
    | "UnknownArchitecture"
    | "UnknownClient"
    | "UnknownCpuFeature"
    | "UnknownCpuModel"
    | "UnknownExpressionOpcode"
    | "UnknownField"
    | "UnknownHost"
    | "UnknownHostName"
    | "UnknownHttpMethod"
    | "UnknownMessageType"
    | "UnknownName"
    | "UnknownObjectFormat"
    | "UnknownOid"
    | "UnknownOperatingSystem"
    | "UnknownPDBVersion"
    | "UnknownPeer"
    | "UnknownQuery"
    | "UnknownTopicQuery"
    | "UnknownTorrent"
    | "UnknownTotalSystemMemory"
    | "UnknownTracker"
    | "UnmappedMemory"
    | "UnmatchingPDB"
    | "UnrecognizedFormat"
    | "UnrecognizedGnuLibCFileName"
    | "UnrecognizedVolume"
    | "UnrecoverableInvalidExe"
    | "UnrequestedBlock"
    | "UnresolvedScope"
    | "UnsafeAddressAccepted"
    | "UnsafeProgram"
    | "Unseekable"
    | "UnspecifiedBlockId"
    | "UnsuportedAbbrevEncoding"
    | "Unsupported"
    | "UnsupportedAddrSize"
    | "UnsupportedArchitecture"
    | "UnsupportedArrayElement"
    | "UnsupportedAugmentation"
    | "UnsupportedBlockId"
    | "UnsupportedBlockInfoRecord"
    | "UnsupportedClock"
    | "UnsupportedCompressionMethod"
    | "UnsupportedCryptoProvide"
    | "UnsupportedCryptoSelection"
    | "UnsupportedDebugInfo"
    | "UnsupportedDwarfVersion"
    | "UnsupportedEncoding"
    | "UnsupportedFeature"
    | "UnsupportedFlags"
    | "UnsupportedMandatoryOption"
    | "UnsupportedOperation"
    | "UnsupportedPemLabel"
    | "UnsupportedPieceLength"
    | "UnsupportedPrivateKey"
    | "UnsupportedRegister"
    | "UnsupportedReparsePointType"
    | "UnsupportedRsaPrivateKey"
    | "UnsupportedScheme"
    | "UnsupportedService"
    | "UnsupportedTarget"
    | "UnsupportedUriScheme"
    | "UnsupportedVersion"
    | "Unused"
    | "UploadRequiresReject"
    | "UploadsFull"
    | "UpnpGatewayNotFound"
    | "UpnpMappingAttemptsExhausted"
    | "UpnpPortConflict"
    | "UpnpRandomExhausted"
    | "UriMissingHost"
    | "UrlDataTooLarge"
    | "UserFdQuotaExceeded"
    | "UserMarkQuotaExceeded"
    | "UserNotFound"
    | "Utf16InvalidStartCodeUnit"
    | "Utf8CannotEncodeSurrogateHalf"
    | "Utf8CodepointTooLarge"
    | "Utf8EncodesSurrogateHalf"
    | "Utf8ExpectedContinuation"
    | "Utf8InvalidStartByte"
    | "Utf8OverlongEncoding"
    | "UtpAddressFamilyMismatch"
    | "UtpClockBackwards"
    | "UtpConnectionCollision"
    | "UtpDialClaimed"
    | "UtpMuxAlreadyRunning"
    | "UtpMuxBusy"
    | "UtpMuxClosed"
    | "UtpMuxFull"
    | "UtpPeerCanceled"
    | "UtpTransportCapacity"
    | "ValueNameNotFound"
    | "ValueTooLong"
    | "VersionTooLong"
    | "VolumeCorrupted"
    | "VolumeFull"
    | "WeakParameters"
    | "WeakPublicKey"
    | "WebSocketAcceptMismatch"
    | "WebSocketAliasedBuffer"
    | "WebSocketBorrowed"
    | "WebSocketBytesFull"
    | "WebSocketClosed"
    | "WebSocketConnectionTruncated"
    | "WebSocketControlBudgetFull"
    | "WebSocketDuplicateHeader"
    | "WebSocketExtensionsUnsupported"
    | "WebSocketFragmentsFull"
    | "WebSocketFrameTooLarge"
    | "WebSocketFramesFull"
    | "WebSocketHeaderTooLarge"
    | "WebSocketIncomplete"
    | "WebSocketInvalidClose"
    | "WebSocketInvalidControl"
    | "WebSocketInvalidLength"
    | "WebSocketInvalidUpgrade"
    | "WebSocketInvalidUtf8"
    | "WebSocketMaskedServer"
    | "WebSocketMessageTooLarge"
    | "WebSocketNonCanonicalLength"
    | "WebSocketNotBorrowed"
    | "WebSocketOpcodeUnsupported"
    | "WebSocketReservedBits"
    | "WebSocketStatusRejected"
    | "WebSocketSubprotocolUnsupported"
    | "WebSocketUnexpectedContinuation"
    | "WebSocketUnexpectedData"
    | "WebSocketUpgradeBodyUnsupported"
    | "WebSocketUrlTooLarge"
    | "WebSocketWorkspaceChanged"
    | "WebSocketWritePlatformUnsupported"
    | "WebseedEngineObservationTimeout"
    | "WebseedUnavailable"
    | "WebseedsChanged"
    | "WindowOversize"
    | "WindowSizeUnknown"
    | "WindowTooSmall"
    | "WindowsSdkNotFound"
    | "WorkerBusy"
    | "WorkersNotIdle"
    | "WouldBlock"
    | "WouldExceedMaximumResidentSetSize"
    | "WriteFailed"
    | "WriteProtected"
    | "WrongChecksum"
    | "WrongConnectionId"
    | "WrongGzipChecksum"
    | "WrongGzipSize"
    | "WrongStoredBlockNlen"
    | "WrongType"
    | "WrongZlibChecksum"
    | "XmlDeclarationForbidden"
    | "XmlEntityForbidden"
    | "ZeroconfResponseRejected"
    | "ZigIsTheCCompiler"
    | "Zip64CentralDirectoryOffsetMismatch"
    | "Zip64CentralDirectorySizeMismatch"
    | "Zip64RecordCountTotalMismatch"
    | "ZipBadCd64Size"
    | "ZipBadCdOffset"
    | "ZipBadDirectorySize"
    | "ZipBadEndRecord64Sig"
    | "ZipBadExtraFieldSize"
    | "ZipBadFileOffset"
    | "ZipBadFilename"
    | "ZipBadLocatorSig"
    | "ZipCdOversized"
    | "ZipCdUndersized"
    | "ZipDecompressTruncated"
    | "ZipDiskRecordCountTooLarge"
    | "ZipEncryptionUnsupported"
    | "ZipEndRecord64SizeTooSmall"
    | "ZipEndRecord64UnhandledExtraData"
    | "ZipFilenameHasBackslash"
    | "ZipInsufficientBuffer"
    | "ZipInvalid"
    | "ZipMismatchCompLen"
    | "ZipMismatchCrc32"
    | "ZipMismatchFilenameLen"
    | "ZipMismatchFlags"
    | "ZipMismatchModDate"
    | "ZipMismatchModTime"
    | "ZipMismatchUncompLen"
    | "ZipMismatchVersionNeeded"
    | "ZipMultiDiskUnsupported"
    | "ZipNoEndRecord"
    | "ZipTruncated"
    | "ZipUnsupportedVersion"
    | "ZipUnsupportedZip64DiskCount"
    | "SharedSocketBusy"
    | "SharedSocketUnavailable"
    | "SharedSocketRelayed"
    | "TestExpectedPeer"
    | "UnresolvedAddress"
    | "WebseedUnresolved"
    | "ActiveTransfersAboveLoaded"
    | "ClientVersionTooLong"
    | "InvalidIdentitySettings"
    | "SocketOptionUnavailable"
    | "ThreadLimitReached"
    | "ProxyUdpAssociateFailed"
    | "IdnaHostnameRejected"
    | "TrackerAnnounceLimited"
    | "UnknownAssociation"
    | "UnsolicitedSource"
    | "UdpNetworkError"
    | "RelayUnavailable"
    | "DhtRelayNotReopened"
    | "SeedNotListening"
    | "ExpectedTargetDial"
    | "MissingHolepunchConnect"
    | "RelaySeedFailed"
    | "EngineCloseTooSlow"
    | "PortMappingStopHung"
    | "PortMappingStopTooSlow"
    | "PortMappingUpdateTooSlow"
    | "RtcReofferTooSlow"
    | "TransferEndedEarly"
    | "JobCapacityExceeded"
    | "TestBufferTooSmall"
    | "TestPacingStall"
    | "TestRetransmissionMissing"
    | "StreamStorageUnavailable"
    | "Alpha"
    | "Beta"
    | "Gamma"
    | "SsrfRejected"
    | "TestPeerErrorTimeout"
    | "TestTransferCorrupted"
    | "TestTransferTimeout"
    | "HybridInconsistent"
    | "LocalTransferFailure"
    | "TestSlotMissing"
    | "PeerTimeout";

const names_text = `NativeFailure
EngineClosed
EngineBusy
EngineAlreadyOpen
InvalidHandle
InvalidTransferHandle
TransferCapacityExceeded
GenerationExhausted
TransferNotPaused
TransferNotRunning
MetadataNotReady
RangeNotReady
StorageNotReady
InvalidFileIndex
InvalidRange
InvalidReadLength
InvalidTimeout
InvalidResumeFlag
InvalidSeedOptions
InvalidConnectionLimit
InvalidListenAddress
ScopedAddressUnsupported
InvalidEngineText
InvalidOutputPath
InputTooLarge
ExpectedUnsharedUint8Array
DetachedArrayBuffer
WasmBinaryRequired
NativeEngineRequired
InvalidNativeAddon
InvalidNativeResult
MissingWasmMemory
InvalidWasmExports
InvalidEngineSession
InvalidEngineHandle
InvalidEngineRead
InvalidEngineHeader
InvalidEngineLength
InvalidEngineSnapshot
InvalidEngineCounters
InvalidEngineMetadata
InvalidAbiSpan
InvalidAbiHeader
InvalidAbiLength
InvalidAbiFile
InvalidAbiTotal
BufferTooSmall
UnexpectedEof
UnsupportedFormat
InvalidFormat
NestingTooDeep
Overflow
TooManyKeys
DuplicateKey
UnsortedKeys
LeadingZero
NegativeZero
SourceTooLarge
InvalidFieldType
InvalidFileMode
InvalidLength
InvalidPath
InvalidPieceLength
InvalidPieces
InvalidText
MissingField
InvalidMetadata
InvalidScheme
MissingExactTopic
InvalidInfoHash
ConflictingInfoHash
InvalidEscape
InvalidParameter
TooManyParameters
UnsupportedExactTopic
TooManyFiles
FileLengthMismatch
HashMismatch
QueueFull
InvalidCallback
InvalidRequestId
InvalidEngineRequest
InvalidEngineOperation
NodeApiFailure
ConcurrencyUnavailable
OutOfMemory
Canceled
Timeout
PathAlreadyExists
FileNotFound
AccessDenied
NoSpaceLeft
SystemResources
InputOutput
ConnectionRefused
ConnectionResetByPeer
ConnectionTimedOut
NetworkUnreachable
HostUnreachable
NoPeers
TooManyPeers
TooManyTrackers
TrackerFailure
MetadataRejected
InfoHashMismatch
EndOfStream
InvalidProtocol
InvalidTrackerList
TooManyTrackerTiers
TrackerUrlTooLarge
InvalidTrackerUrl
InvalidTrackerIndex
InvalidTrackerAddress
TimerOverflow
AddressFamilyUnsupported
InvalidDeadline
UnsupportedTrackerScheme
CounterExhausted
InvalidDhtBootstrap
PrivateTorrentDhtForbidden
TooManyDhtNodes
TooManyDhtPeers
TooManyPackets
DhtAnnounceRejected
PexNotNegotiated
PexInvalidMessage
PexRateLimited
PexSourceCapacityExceeded
PexInvalidHandshake
TooManyPexPeers
PexForbiddenAddress
UploadPieceUnavailable
UploadIntegrityMismatch
FileNotSelected
HttpInvalidResponse
HttpStatusRejected
HttpHeaderTooLarge
HttpBodyTooLarge
HttpResponseTooLarge
HttpTruncatedResponse
HttpContentEncodingUnsupported
CertificateAuthorityRequired
CertificateChainEmpty
CertificateChainLoop
CertificateExpired
CertificateHostMismatch
CertificateInputTooLarge
CertificateIssuerMismatch
CertificateKeyUsageInvalid
CertificateNamesTooLarge
CertificateNotYetValid
CertificatePathTooLong
CertificatePublicKeyInvalid
CertificatePurposeInvalid
CertificateServerIsAuthority
CertificateSignatureInvalid
CertificateUntrusted
DerTooLarge
DuplicateCertificateExtension
InvalidCertificate
InvalidCertificateName
InvalidCertificateSpan
InvalidCertificateTime
InvalidDer
InvalidHostName
TlsAuthenticationFailed
TlsConnectionTruncated
TlsFinishedInvalid
TlsHandshakeBusy
TlsHandshakeTooLarge
TlsInvalidContentType
TlsInvalidHandshake
TlsInvalidKdfLength
TlsInvalidKeyShare
TlsInvalidRecord
TlsPeerAlert
TlsRecordLimit
TlsRecordTooLarge
TlsRetryUnsupported
TlsSequenceExhausted
TlsTruncatedRecord
TlsTrustRequired
TlsUnexpectedMessage
TlsUnsupportedNegotiation
TooManyCertificateExtensions
TooManyCertificateNames
TooManyCertificates
TooManyDerNodes
UnsupportedCertificateAlgorithm
UnsupportedCertificateConstraint
UnsupportedCertificateName
UnsupportedCertificateVersion
UnsupportedCriticalCertificateExtension
UnsupportedDerTag
InvalidDhtNodeId
ConflictingPaths
HardLinkUnsupported
HybridUnsupported
InvalidBlock
InvalidFileTree
InvalidHashRequest
InvalidMerkleLayer
InvalidMerkleState
InvalidMessageLength
InvalidMetadataSpan
InvalidPieceIndex
InvalidPieceLayers
InvalidPiecesRoot
InvalidPort
MerkleBuilderFinished
MerkleDepthExceeded
MerkleEmptyFile
MerkleFileTooLarge
MerkleLayerNotRequired
MerkleRootMismatch
MissingPieceLayer
MissingPieceLayers
NoTransport
OrphanPieceLayer
PieceTooLarge
RequestRejected
SelectedFilesUnsupported
TooManyPieces
TruncationAccepted
UnexpectedHashResponse
UnsafePathAccepted
UnsafeSymlinkAccepted
UnsolicitedBlock
UnsupportedFileAttributes
UnsupportedMetaVersion
MetainfoTooLarge
InvalidLayerPlan
InvalidBuffers
MismatchedHashResponse
HashRequestRejected
HashFrameLimit
UnknownPiecesRoot
InvalidHashCount
IncompleteHashProof
InvalidMerklePadding
UnsupportedPeerAddress
InvalidHybrid
HybridMismatch
MessageTooLarge
ClockWentBackwards
InputBusy
InvalidInputBuffer
SessionFailed
StorageFlushFailed
StorageWriteFailed
TransportWriteFailed
UnsupportedMessage
ExpectedRTCDataChannel
ReliableOrderedChannelRequired
InvalidPeerId
InvalidJson
DuplicateField
TooManyTokens
InvalidSdp
TrackerCounterTooLarge
InvalidTrackerReply
InvalidTrackerIdentity
InvalidTrackerInterval
OutputTooSmall
InvalidIceServer
InvalidTrackerOptions
InvalidSessionDescription
InvalidTrackerMessage
PeerConnectionFailed
TrackerConnectionClosed
TrackerConnectionFailed
TrackerQueueFull
UnexpectedDataChannel
UnexpectedTrackerAnswer
PrivateTorrentUnsupported
BitfieldOutOfOrder
ConflictingBlock
ExtensionsRequired
InvalidAbortSignal
InvalidBitfield
InvalidMetadataBuffers
InvalidMetadataState
InvalidTrackerStatus
MessagePending
MetadataDisabled
MetadataFrameLimit
MetadataNotNegotiated
MetadataQueueFull
ReceiverFailed
SizeMismatch
TimeOverflow
UnexpectedPeerData
UnsolicitedMetadata
UnsupportedMagnetParameter
InvalidStorage
MissingTrackerOffer
StorageReadFailed
TruncatedFrame
UploadQueueFull
InputEnded
AutoSeedingUnsupportedFormat
AutoSeedingSelectedFilesUnsupported
AddressInUse
StagePlatformUnsupported
StageClosed
StageNotReceiving
StageNotVerified
MissingBlocks
StageIntegrityMismatch
OverlappingBuffers
StageCapacityExceeded
DhtListenerAlreadyRunning
DhtCacheInvalid
DhtCacheBusy
DhtCachePermissions
DhtCachePathInvalid
DhtCachePlatformUnsupported
DhtCacheAlreadyOpen
DhtCacheClosed
DhtCacheCapacity
DhtCacheDuplicate
DhtCacheFinished
BufferOverlap
InvalidDhtListenerOptions
InvalidDhtListenerSnapshot
DhtListenerFailed
InvalidTransport
UnsupportedTransport
ConnectionReset
ConnectionClosed
InvalidHandshake
InvalidFilePriority
FilePriorityCountMismatch
FilePolicyBusy
FilePolicyGenerationExhausted
InvalidFilePolicyGeneration
FilePolicyNotReady
FilePolicyNotEnabled
DynamicSelectionUnsupportedFormat
DynamicSelectionAutoSeedUnsupported
InvalidFilePolicySnapshot
StreamNotReady
StreamReservationExpired
StreamWorkRevisionExhausted
InvalidStreamReservation
StaleStreamReservation
InvalidStreamReservationRevision
StreamReservationLimit
StreamReservationGenerationExhausted
InvalidStreamFence
StaleStreamFence
InvalidStreamFenceRevision
StreamFenceLimit
StreamFenceGenerationExhausted
StreamFenceCaptureExhausted
InvalidRateLimit
InvalidRateSnapshot
UploadRequestsFull
InvalidRequestQueue
InvalidRateScope
CreationBusy
InvalidCreationJob
InvalidCreationSnapshot
TooManyDirectories
SourceChanged
InvalidFileKind
InvalidFileCount
PathConflict
InvalidAnnounce
TruncatedInput
PathTooLong
InvalidCreationOptions
CreationCleanupFailed
SuperSeedingRequiresComplete
LsdMulticastUnsupported
InvalidLsdHops
LsdInterfaceRequired
LsdSocketClosed
LsdPacketTooLarge
InvalidLsdSocketOption
InvalidLsdNetwork
InvalidLsdCookie
TooManyLsdTransfers
InvalidLsdInterface
LsdClockWentBack
TooManyLsdHashes
InvalidLsdAnnounce
LsdAlreadyInitialized
LsdNotInitialized
LsdAlreadyRunning
DuplicateLsdInterface
LsdInterfaceConfigurationChanged
InvalidLsdFeed
InvalidLsdSubscription
InvalidLsdStatus
InvalidLsdOptions
InvalidLsdSnapshot
NetworkDown
LsdInterfaceEnumerationUnsupported
LsdInterfaceEnumerationTooLarge
InvalidLsdInterfaceSnapshot
TooManyLsdInterfaces
LsdNoEligibleInterfaces
InvalidIncomingRoute
DuplicateIncomingHash
TooManyIncomingRoutes
InvalidTcpListenerOptions
InvalidTcpListenerSnapshot
InvalidNatPmpOptions
InvalidNatPmpSnapshot
NatPmpAlreadyRunning
NatPmpBufferTooSmall
NatPmpGatewayRefused
NatPmpInvalidAttempts
NatPmpInvalidLease
NatPmpInvalidPort
NatPmpInvalidResponse
NatPmpInvalidTimestamp
NatPmpLeaseExpired
NatPmpNoResponse
NatPmpRandomExhausted
NatPmpResponseMismatch
NatPmpTooManyPackets
NatPmpUnsupportedVersion
SymlinkTargetUnsafe
SymlinkMismatch
SymlinkEscapesRoot
SymlinkMappingUnsupported
SymlinkPlaceholderModified
InvalidSymlink
VirtualFile
FileTooLarge
InvalidStorageRange
InvalidAttributes
InvalidFileHash
InvalidList
InvalidLocalDataHints
UnsupportedMerkleTorrent
AmbiguousPieceHashes
InvalidRootHash
InvalidHashList
InvalidPieceCount
InvalidProofNode
DuplicateProofNode
MissingProofHash
TooManyProofEntries
InvalidTree
InvalidMetainfo
AlgorithmKeyMismatch
InvalidPublicKey
InvalidSignatureEncoding
InvalidSignatures
InvalidSigner
SignatureMismatch
SignerNotFound
TooManySignatures
MissingCertificate
UnsupportedRsaModulus
UnsortedFiles
InvalidMetadataSize
AlreadyVerified
UnexpectedPayload
UnsupportedMessageType
InvalidWebseedList
TooManyWebseeds
WebseedUrlTooLarge
InvalidWebseedCatalog
InvalidWebseedIndex
InvalidWebseedRoute
InvalidCatalog
QueryUnsupported
DirectoryUrlRequired
SourceDisabled
SourceRouteDenied
MetadataNotAuthenticated
ProxyTransportUnavailable
InvalidProxyDestination
LocalResolutionRequired
StatusRejected
RedirectRejected
MissingRangeHeaders
HeaderTooLarge
TruncatedHeader
TruncatedBody
ExcessBody
EncodingUnsupported
TransferEncodingUnsupported
InvalidResponse
InvalidNumber
InvalidUrl
InvalidAddress
TooManyRanges
WebseedBusy
SourceBackoff
HttpSeedUnsupported
DhtOperationBusy
InvalidDhtOperation
DhtOperationFailed
InvalidDhtOperationSnapshot
InvalidWebseedKind
DhtItemNotFound
DhtItemLookupRequired
DhtItemCasMismatch
DhtItemSequenceStale
DhtItemPutRejected
DhtItemSaltTooLarge
DhtItemKindMismatch
DhtItemSequenceInvalid
DhtItemValueTooLarge
InvalidDhtItemValue
DhtItemTargetMismatch
DhtItemNoWritableNodes
DhtItemSignatureInvalid
InvalidDhtCrawl
DhtListenerNotListening
DhtBootstrapRequired
DhtScrapeUnavailable
InvalidResumeFormat
InvalidResumeData
MissingResumeInfoHash
TooManyResumeEntries
InvalidResumeBitfield
PortMappingAlreadyRunning
InvalidPortMappingOptions
PortMappingCleanupPending
PortMappingPrivateAddress
InvalidPortMappingSnapshot
GatewayRefused
DeletionRefused
NoResponse
UncorrelatedResponse
InvalidGrant
InvalidDeletion
ClientAddressMismatch
InvalidGateway
MappingOwnershipLost
MappingAlreadyExists
DescriptionRejected
GatewayAddressMismatch
GatewayHostnameForbidden
HttpsGatewayUnsupported
PermanentLeaseForbidden
RelativeControlUrlUnsupported
NoSupportedService
AmbiguousService
MissingControlUrl
ServiceTypeTooLong
NotRunning
MissingSoapField
InvalidExternalAddress
InvalidIpFilterFlags
TooManyPortFilterRules
InvalidPortFilterFlags
InvalidPortFilterRange
PortBlocked
InvalidPeerClass
CheckQueueFull
CheckNotQueued
InvalidCheckQueueLimit
RecheckUnsupported
ResumeInfoHashMismatch
SwarmOptionsUnsupportedFormat
InvalidSwarmOptions
InvalidChokerConfig
IpFilterTransportUnsupported
TooManyIpFilterRanges
InvalidIpFilterRange
IpAddressBlocked
AlreadyRunning
InvalidConfig
InvalidPeerFilter
ProxyExposureDenied
InvalidSessionState
InvalidProxyAddress
ProxyTypeUnsupported
ProxyHostnameUnsupported
SslTorrentRequired
TcpListenerRequired
I2pMixedPeerDenied
I2pTrackerRequiresSam
TrackerDeferred
PeerRelayStopped
PeerRelayFull
SslCertificateRequired
SslListenerBusy
SslTorrentNameTooLong
SslIdentityTooLarge
SslIdentityInvalid
I2pSessionRequired
I2pSessionBusy
EncryptionRequired
MissingObfuscatedInfoHash
InvalidAnnounceIp
ProxyDnsUnsupported
MissingPublicKey
InvalidSalt
ConflictingSalt
ConflictingPublicKey
InvalidMutableTorrentValue
MissingInfoHash
InvalidUpdateUrl
InvalidOriginator
InvalidUpdateTorrent
NotRssFeed
MissingChannel
InvalidTtl
MissingEnclosureUrl
TooManyItems
InvalidXml
InvalidXmlCharacter
InvalidXmlEncoding
InvalidXmlName
MismatchedXml
MultipleRoots
TooManyAttributes
TooManyElements
TruncatedXml
UnknownEntity
XmlDoctypeForbidden
XmlTooLarge
DuplicateAttribute
InvalidAttribute
InvalidEntity
InvalidPeerLimit
RtcTrackersFull
RtcTrackerAddressRequired
RtcBindAddressRequired
RtcDiscoveryFull
WebSocketSchemeUnsupported
HolepunchUnavailable
InvalidAlertQueueSize
InvalidQueueSettings
TorrentNotQueued
PeerTableFull
InvalidPeerLease
DhtAddressRequired
DhtStateTooLarge
InvalidDhtState
InvalidDhtSettings
InvalidDhtRateLimit
NonPublicDhtAddress
TooManyDhtTorrents
DhtTorrentAlreadyRegistered
InvalidDhtTorrent
TooManyDhtRouters
InvalidDhtRouter
DhtResolverRequired
DhtDisabled
InvalidCapacity
InvalidStorageSettings
InvalidPartFile
RenameUnsupported
SamePath
NestedPath
WebseedNotFound
NoAddress
CrossDevice
InvalidStorageResult
InvalidWebseedListing
InvalidWebseedAddress
InvalidMoveFlags
InvalidWebseedSource
TrackerUpdatePending
InvalidTrackerSettings
ScrapeUnsupported
TrackerWarning
InvalidNumWant
ScrapeTorrentMissing
InvalidScrapeCount
InvalidScrapeInterval
TrackerRetired
InvalidTrackerTier
InvalidTrackerListing
NotFeedTorrent
FeedNotMultiFile
InvalidFeedDictionary
InvalidFeedLink
InvalidArchive
FeedItemMissingSha1
FeedIsArchive
FeedNotArchive
FeedSubscriptionFull
FeedSubscriptionNotFound
FeedSubscriptionsExhausted
LocalTrackerNotFound
PieceNotAvailable
InvalidPiecePriority
PiecePriorityCountMismatch
TooManyPieceReads
PieceControlsUnavailable
InvalidDownloadQueue
TooManyDeadlines
InvalidTurnUrl
TurnServersFull
TurnSchemeUnsupported
TurnTlsUnsupported
TurnTransportUnsupported
TurnServerAddressRequired
TurnCredentialBounds
TurnCredentialEncodingUnsupported
ActiveTransfersExhausted
Aborted
AcceptedNonPublicAddress
AcceptedTruncatedEnvelope
AcceptedTruncation
ActionLimitExceeded
ActionQueueFull
AddressFamilyMismatch
AddressUnavailable
AddressUnsupported
AlertTimeout
AliasLimit
AliasLoop
AliasedIpFilterStorage
AllocatorRequired
AllowedFastFull
AlreadyConnected
AlreadyReported
AlreadyStarted
AlreadyTerminated
AnalysisFail
AntivirusInterference
ApiLevelQueryFailed
AppDataDirUnavailable
ArgumentsInvalid
AssociationClosed
AttemptCapacity
AuthenticationFailed
AuthenticationRejected
AuthenticationUnsupported
Bad
BadBufferSize
BadFd
BadGzipHeader
BadHeader
BadMagic
BadName
BadPathName
BadString
BadSymtab
BadToken
BadVersion
BadZlibHeader
BlockOversize
BlockedByFirewall
BodyMismatch
BrokenPipe
BufferInvalid
BufferUnderrun
BuffersNotRegistered
CCompilerCannotFindHeaders
CCompilerCrashed
CCompilerExitCode
CacheCheckFailed
CancelRequested
CarriedBytesTooLarge
CertificateAlgorithmMismatch
CertificateAuthorityBundleTooBig
CertificateBundleLoadFailure
CertificateFieldHasInvalidLength
CertificateFieldHasWrongDataType
CertificateHasInvalidBitString
CertificateHasUnrecognizedObjectId
CertificateIssuerNotFound
CertificateSignatureAlgorithmMismatch
CertificateSignatureAlgorithmUnsupported
CertificateSignatureInvalidLength
CertificateSignatureNamedCurveUnsupported
CertificateSignatureUnsupportedBitCount
CertificateTimeInvalid
CertificateTooLarge
CertificateTorrentNameMismatch
ChecksumFailure
ClockRegression
ClockUnavailable
CloseDrainLimit
Closed
CodepointTooLarge
CompletionQueueOvercommitted
CompressedSizeMismatch
CompressionLimit
CompressionUnsupported
CompromisedData
ConfigurationTooLarge
ConflictingAlias
ConflictingTrackerPolicy
ConnectionAborted
ConnectionCapacityExceeded
ConnectionClose
ConnectionExpired
ConnectionFin
ConnectionNotReady
ConnectionPending
ContentOversize
ContentTooLarge
ContextTooLong
CorruptInput
CorruptPasswordFile
CorruptedData
CounterContention
CrcError
CrcMismatch
CurrentDirUnlinked
DanglingSurrogateHalf
DarwinSdkNotFound
DcepAliasedBuffer
DcepAssociationAbortRequired
DcepCanceled
DcepChannelBusy
DcepChannelClosed
DcepChannelClosing
DcepChannelNotOpen
DcepInvalidLength
DcepInvalidReliability
DcepInvalidStream
DcepInvalidStreamCount
DcepInvalidUtf8
DcepMessageTooLarge
DcepNoPendingControl
DcepPartialReliabilityAbsent
DcepTruncated
DcepUnexpectedAck
DcepUnexpectedUnorderedData
DcepUnorderedControl
DcepUnsupportedChannel
DcepUnsupportedMessage
DcepUnsupportedPpid
DcepWrongStreamParity
DeadLock
DecompressedSizeMismatch
DetectingNetworkConfigurationFailed
DeviceBusy
DeviceError
DhtAddressConflict
DhtAnnounceMissing
DhtAnnounceTimeout
DhtClockBackwards
DhtIdentityConflict
DhtIdentityNotUpdated
DhtItemSequenceExhausted
DhtItemStoreFull
DhtListenerSnapshotStale
DhtNoReply
DhtNodeNotFound
DhtPacketTooLarge
DhtPeerHashFull
DhtPeerNotFound
DhtPeerStoreFull
DhtRelayNotConverged
DhtRoutesNotConverged
DhtRoutingCapacity
DhtStateDuplicateFamily
DhtStateNotPublished
DhtTimerOverflow
DhtTokenTooLarge
DhtTransactionCollision
DhtTransactionExhausted
DhtWithheldReplyNotObserved
DhtWrongAddressFamily
DictionaryIdFlagUnsupported
DirNotEmpty
DisabledExtension
DiscoveryAddressFamilyUnsupported
DiskQuota
DistinctPortsRequired
DivisionByZero
DownloadFailed
DtlsAliasedBuffer
DtlsApplicationMismatch
DtlsAuthenticationFailed
DtlsCanceled
DtlsCertificateLimit
DtlsCertificateRequired
DtlsClientAuthenticationRequired
DtlsClosed
DtlsClosedDuringHandshake
DtlsConflictingFragment
DtlsCookieLimit
DtlsDatagramTooLarge
DtlsDuplicateExtension
DtlsEmptyFlight
DtlsEmptyFragment
DtlsExtendedMasterSecretRequired
DtlsExtensionLimit
DtlsFingerprintMismatch
DtlsFinishedMismatch
DtlsFlightBusy
DtlsFlightBytesFull
DtlsFlightItemsFull
DtlsFlightNotStarted
DtlsFlightRetryLimit
DtlsHandshakeMessageLimit
DtlsHandshakeSequenceLimit
DtlsHandshakeTimeout
DtlsHandshakeTooLarge
DtlsInvalidAlert
DtlsInvalidCcs
DtlsInvalidContentType
DtlsInvalidCookie
DtlsInvalidDeadline
DtlsInvalidFingerprint
DtlsInvalidFragment
DtlsInvalidHandshake
DtlsInvalidIdentityTime
DtlsInvalidKeyShare
DtlsInvalidMtu
DtlsInvalidRecord
DtlsInvalidRole
DtlsInvalidSignature
DtlsKdfLimit
DtlsMissingApplication
DtlsNoBorrow
DtlsNotConnected
DtlsPeerAlert
DtlsProbeTimeout
DtlsRecordTooLarge
DtlsRecordsFull
DtlsRenegotiationUnsupported
DtlsReplayDuplicate
DtlsReplayTooOld
DtlsSecretsNotErased
DtlsSequenceExhausted
DtlsTrailingRecord
DtlsTranscriptLimit
DtlsTruncatedHandshake
DtlsTruncatedRecord
DtlsUnencryptedApplication
DtlsUnexpectedHandshake
DtlsUnexpectedProtection
DtlsUnexpectedRecord
DtlsUnsupportedAlpn
DtlsUnsupportedCertificate
DtlsUnsupportedExtension
DtlsUnsupportedFingerprint
DtlsUnsupportedGroup
DtlsUnsupportedHandshake
DtlsUnsupportedNegotiation
DtlsUnsupportedSignature
DtlsUnsupportedVersion
DtlsWrongEpoch
DuplexProgressStalled
DuplicateConnection
DuplicateExtensionId
DuplicateHeader
DuplicateIpFilterConnection
DuplicateLsdHeader
DuplicatePeer
DuplicatePiece
DuplicateRequest
DuplicateSack
DuplicateSoapField
DuplicateUpload
DwordNotFound
DynamicSelectionUnsupported
EOF
ElementNotFound
ElfHashTableNotFound
ElfStringSectionNotFound
ElfSymSectionNotFound
EmptyCertificate
EmptyPayload
EmptyPem
EmptyPiece
EmptyPieceSlot
EncryptedPrivateKeyUnsupported
EncryptionDisabled
EncryptionStateLost
EndOfFile
EndOfMedia
EntriesNotInRange
EntriesNotPowerOfTwo
EntriesZero
EntropyUnavailable
EnvironmentVariableMissing
Error
EvenModulus
EventNotFound
EventNotSupported
EventRequiresUnsupportedCpuFeature
ExceededMaxDepth
ExecNotSupported
ExitCodeFailure
Expected
ExpectedDial
ExpectedEncryption
ExpectedError
ExpectedInitiatorPortTargetPort
ExpectedLoadPathOrWriteTorrentSavePathOutput
ExpectedLsdPacketMissing
ExpectedRc4
ExpectedRoleAddressHashRootCertKeyNamePayloadDirection
ExpectedRoleAddressInfohashPayloadDirection
ExpectedRoundtripInputOutputOrWriteOutput
ExpectedSecondSurrogateHalf
ExpectedSend
ExpectedTimeout
ExpectedTlsRelay
Expired
ExposedCompleteSeed
ExtensionsUnsupported
FailedButCacheIntact
FailedTest
FastNegotiationStarted
FastOpenAlreadyInProgress
FastRecoveryStalled
FastSetExhausted
FieldInAttrNeedsZeroing
FileBusy
FileDescriptorInBadState
FileDescriptorInvalid
FileDescriptorNotASocket
FileLocksUnsupported
FilePolicyRequired
FileSystem
FileSystemFailure
FileTooBig
FilesAlreadyRegistered
FilesEmpty
FilesNotRegistered
FilterAdmittedUnsolicitedSyn
FilteredSynNotObserved
FixtureActionUnsupported
FixtureAllocationMissing
FixtureAllocationsFull
FixtureDataMissing
FixtureFrameBudget
FixtureHeaderBudget
FixtureInvalidAnswer
FixtureInvalidIdentity
FixtureInvalidKey
FixtureInvalidLifetime
FixtureInvalidMessage
FixtureInvalidOffers
FixtureMessageTooLarge
FixtureMissingIdentity
FixtureMissingKey
FixtureOpcodeUnsupported
FixturePeerChanged
FixturePeerMissing
FixturePermissionMissing
FixturePermissionsFull
FixtureRegistrationTimeout
FixtureStunClass
FixtureUnexpectedClass
FixtureUnexpectedIndication
FixtureUnmaskedFrame
FixtureUnsupportedMethod
Foo
FragmentUnsupported
FragmentedSoapField
FrameBudgetExceeded
FrameTooLarge
GLibCNotFound
GatewayDiscoveryUnsupported
GatewayNotFound
GatherAddressFamily
GatherAliasedInput
GatherClosed
GatherDuplicateAddress
GatherDuplicateError
GatherFinished
GatherInvalidError
GatherInvalidSocket
GatherInvalidTimeout
GatherMissingAddress
GatherMissingError
GatherNotMapped
GatherPacketsFull
GatherServerRejected
GatherTimeout
GatherUnexpectedClass
GatherUnknownAttribute
GatherUnknownTransaction
GatherWrongSource
HandoffFull
HandoffRefused
HandoffUnavailable
HandshakeTooLarge
HardwareFailure
HashUnavailable
HelperBusy
HolepunchUnsupported
HttpChunkInvalid
HttpChunkTruncated
HttpConnectionClosing
HttpConnectionHeaderUnsupported
HttpContentDecodingFailed
HttpDecodedBodyTooLarge
HttpError
HttpExpectationFailed
HttpHeaderContinuationsUnsupported
HttpHeadersInvalid
HttpHeadersOversize
HttpRedirectLocationInvalid
HttpRedirectLocationMissing
HttpRedirectLocationOversize
HttpRequestTruncated
HttpTransferEncodingUnsupported
HuffmanTreeIncomplete
HybridLost
I2pCompactPeersInvalid
I2pDestinationCertificateUnsupported
I2pDestinationCryptoTypeUnsupported
I2pDestinationLengthMismatch
I2pDestinationSignatureTypeUnsupported
I2pDestinationTooLarge
I2pDestinationTooShort
I2pInvalidAddress
I2pInvalidBase32
I2pInvalidBase64
IceActionsFull
IceAliasedBuffer
IceCanceled
IceCandidateSocketConflict
IceCandidatesFrozen
IceConsentExpired
IceConsentNotEstablished
IceConsentRevoked
IceCounterExhausted
IceDuplicateAttribute
IceFoundationsFull
IceGenerationExhausted
IceInvalidBase
IceInvalidCredentials
IceInvalidErrorCode
IceInvalidFoundation
IceInvalidNomination
IceInvalidPriority
IceInvalidResponse
IceInvalidRole
IceInvalidTimeout
IceLocalCandidatesFull
IceMissingPriority
IcePacketsFull
IcePairsFull
IceRemoteCandidatesFull
IceRenominationUnsupported
IceResponsesFull
IceRestartCredentialsRequired
IceTimeout
IceUnexpectedClass
IceUnknownAttribute
IceUnknownTransaction
IceWrongMappedFamily
IceWrongSource
IceWrongUsername
IcmpError
IdentityElement
IncompatibleRegisterSize
IncompatibleVersion
Incomplete
IncompleteExpressionContext
IncompleteHuffmanTree
InfoNotDictionary
InitialPayloadTooLarge
InitiatorSynNotObserved
InnerCarriageReturn
InodeMountFail
InputBufferUndersize
InstallationNotFound
InsufficientEntropy
InterfaceEnumerationUnsupported
InterfaceNotFound
Interrupted
Invalid
InvalidAbbrevId
InvalidAbiVersion
InvalidAck
InvalidAnnounceList
InvalidAnnounceUrl
InvalidArg0
InvalidArguments
InvalidArrayElement
InvalidAttempts
InvalidAuthority
InvalidAvailability
InvalidAvailabilityCount
InvalidBase
InvalidBase64Character
InvalidBase64Padding
InvalidBatchScriptArg
InvalidBitStream
InvalidBitString
InvalidBitmap
InvalidBlockIndex
InvalidBlockRange
InvalidBlockState
InvalidBlockType
InvalidBool
InvalidBridgeCapacity
InvalidBuildIdStyle
InvalidCFAOpcode
InvalidCandidateAccepted
InvalidCertificateEncoding
InvalidChar
InvalidCharacter
InvalidClientCode
InvalidClock
InvalidCode
InvalidCodepoint
InvalidCompactPeers
InvalidCompressedSection
InvalidContentLength
InvalidContributors
InvalidCredentials
InvalidCryptoSelection
InvalidDatagram
InvalidDebugDirectory
InvalidDebugInfo
InvalidDepFile
InvalidDescription
InvalidDhtAddress
InvalidDhtArgument
InvalidDhtBucketIndex
InvalidDhtContacts
InvalidDhtNodeIndex
InvalidDhtPeers
InvalidDhtResponse
InvalidDhtSamples
InvalidDhtScrape
InvalidDhtToken
InvalidDhtTransaction
InvalidDirection
InvalidDiscoveryState
InvalidDnsAAAARecord
InvalidDnsARecord
InvalidDnsCnameRecord
InvalidDnsPacket
InvalidDontHave
InvalidDwarf
InvalidDynamicBlockHeader
InvalidElfClass
InvalidElfEndian
InvalidElfFile
InvalidElfMagic
InvalidElfVersion
InvalidEncoding
InvalidEnd
InvalidEndBlock
InvalidEndpoint
InvalidEntropy
InvalidEnumTag
InvalidExe
InvalidExpression
InvalidExtensionId
InvalidExternalIp
InvalidFastSet
InvalidFileDescriptor
InvalidFileName
InvalidFileSelection
InvalidFixture
InvalidFrameBase
InvalidFrameLength
InvalidFuzzInput
InvalidFuzzOperation
InvalidGnuLibCVersion
InvalidGreeting
InvalidHave
InvalidHeader
InvalidHelper
InvalidHostname
InvalidIdentity
InvalidInfoEncoding
InvalidInfohash
InvalidInput
InvalidIntegralTypeSize
InvalidInterested
InvalidInterval
InvalidIpAddress
InvalidIpFilterLease
InvalidIpFilterPrefix
InvalidIpOverride
InvalidKeyUsage
InvalidLanguage
InvalidLayout
InvalidListenPort
InvalidLiteral
InvalidLsdCapacity
InvalidLsdHeader
InvalidLsdHost
InvalidLsdInfoHash
InvalidLsdPort
InvalidLsdRequest
InvalidMachO
InvalidMachine
InvalidMagic
InvalidMatch
InvalidMessage
InvalidMode
InvalidName
InvalidNameServer
InvalidNetlinkMessage
InvalidNotInterested
InvalidObfuscationVector
InvalidObfuscationWindow
InvalidOpcode
InvalidOperand
InvalidOperatingSystemVersion
InvalidOperation
InvalidOption
InvalidOwner
InvalidPEHeader
InvalidPEMagic
InvalidPacketType
InvalidPadding
InvalidPayload
InvalidPeer
InvalidPeerCounts
InvalidPeerIndex
InvalidPeerSlot
InvalidPeers
InvalidPem
InvalidPieceLease
InvalidPieceSlot
InvalidPkgConfigOutput
InvalidPollInterval
InvalidPoolCapacity
InvalidPortMappingSettings
InvalidPriority
InvalidPriorityWindow
InvalidPrivateKey
InvalidProcessGroupId
InvalidProgram
InvalidProtocolOption
InvalidQuery
InvalidRangeCode
InvalidRateRequest
InvalidRecord
InvalidRecordId
InvalidRegister
InvalidRelay
InvalidRelayOrigin
InvalidReply
InvalidRequest
InvalidReserved
InvalidRole
InvalidRouteTable
InvalidRsaExponent
InvalidSackLength
InvalidSecret
InvalidShareTarget
InvalidShortName
InvalidSignature
InvalidSlotIndex
InvalidSoapAction
InvalidSoapField
InvalidSocket
InvalidSsdp
InvalidStreamDirectory
InvalidStreamRoute
InvalidStrtabSize
InvalidSubExpression
InvalidSwarmSettings
InvalidSwarmState
InvalidSyscall
InvalidSyscallParameters
InvalidTarget
InvalidTestCase
InvalidTestMode
InvalidThread
InvalidTickInterval
InvalidTime
InvalidTopic
InvalidTopicMessage
InvalidTrackerId
InvalidTrackerPacket
InvalidTrackerPolicy
InvalidTrackerResponse
InvalidTrackerTimeout
InvalidTransportOption
InvalidTransportState
InvalidTypeLength
InvalidUpgradeAccepted
InvalidUrlTemplate
InvalidUserAgent
InvalidUserId
InvalidUtf8
InvalidUtpDirection
InvalidUtpMuxCapacity
InvalidUtpMuxRegion
InvalidUtpSettings
InvalidVerificationConstant
InvalidVersion
InvalidVersionDigit
InvalidWorkerCount
InvalidWorkerIndex
InvalidWtf8
InvalidXmlComment
InvalidXmlDeclaration
InvalidZeroconfAddresses
InvalidZeroconfHashes
InvalidZeroconfHost
InvalidZeroconfInstance
IpAddressBanned
IpAddressConflict
IpFilterStorageTooSmall
IsDir
ItBroke
IterativeHashDidNotMatchDirect
IterativeHashWasNotIdempotent
KeyMismatch
KeyNotFound
LargeValue
LazyDependencyNeeded
LengthMismatch
LibCInstallationMissingCcDir
LibCInstallationMissingCrtDir
LibCKernel32LibNotFound
LibCRuntimeNotFound
LibCStdLibHeaderNotFound
LimitTooBig
LinkQuotaExceeded
LoadError
LocalDiscoveryAddressNotExternal
LocalDiscoveryDisabled
LocalDiscoveryPhaseInvalid
LocationTooLong
LockViolation
LockedMemoryLimitExceeded
LoopbackRequired
LsdAnnouncementMissing
LsdCookieTooLarge
LsdServiceDeadline
LsdServiceFailed
MadviseUnavailable
Malformed
MalformedAccuracyLog
MalformedBlock
MalformedCompressedBlock
MalformedFrame
MalformedFseBits
MalformedFseTable
MalformedHuffmanTree
MalformedLiteralsHeader
MalformedLiteralsLength
MalformedLiteralsSection
MalformedSequence
MapTypeOrAttrInvalid
MarkAlreadyExists
MaxDepth
MediaChanged
MemoryLeakDetected
MemoryMappingNotSupported
MessageKindMismatch
MessageOversize
MessageTooLong
MetadataTooLarge
MincoreUnavailable
MissingArguments
MissingCoffSection
MissingConsensus
MissingData
MissingDebugInfo
MissingDhtArgument
MissingDynamicLinkingInformation
MissingEndCertificateMarker
MissingEndOfBlockCode
MissingExtensionHandshake
MissingFin
MissingFinAck
MissingFinalNewline
MissingIdentity
MissingInitialAvailability
MissingListenerAddress
MissingLocation
MissingLsdHost
MissingLsdInfoHash
MissingLsdPort
MissingMaskBit
MissingMessage
MissingObservation
MissingOperatingSystem
MissingPEHeader
MissingPassiveFin
MissingPrefix
MissingReadOnly
MissingReadonly
MissingReply
MissingStartBit
MissingStringTable
MissingTarget
MissingTopic
MissingTorrentPath
ModulusTooSmall
MsvcLibDirNotFound
NameNotFound
NameServerFailure
NameTooLong
NegativeDenominator
NegativeIntoUnsigned
NestedService
NestedSoapField
NetlinkDumpTooLarge
NetlinkRequestRejected
NetworkNotFound
NoAddressReturned
NoBufferSelected
NoDevice
NoLease
NoLongNames
NoMapping
NoMedia
NoNameServers
NoRequests
NoStrtab
NoSymtab
NonCanonical
NonResizable
NondeterministicMemoryUsage
NotADword
NotAPgrpMember
NotAString
NotATerminal
NotAssociatedWithFileSystem
NotDir
NotDynamicLibrary
NotElfFile
NotFound
NotInterested
NotLink
NotNtPath
NotOpenForReading
NotOpenForWriting
NotReady
NotSearchDescription
NotSquare
NotStarted
NotTerminalDevice
NotTopicQuery
NotXzStream
NotZeroconfQuery
NotZeroconfResponse
NullExponent
OSVersionDetectionFail
OctalOverflow
OpcodeNotSupported
OperationUnsupported
OptionUnsupported
OutOfResources
OutputBufferUndersize
OutputTooLong
OverheadTooLarge
OverlargeFooter
OversubscribedHuffmanTree
OwnDhtNode
PR_MPX_ENABLE_MANAGEMENT
PacketBudgetExhausted
PacketTooLarge
PaddingTooLarge
ParamsOutsideAccessibleAddressSpace
ParseError
ParseFailed
ParseZon
PasswordVerificationFailed
PathExceedsLimit
PathMtuRestoreFailed
PathMtuSocketOption
PathMtuUnsupported
PathNotFound
PaxInvalidAttributeEnd
PaxNullInKeyword
PaxNullInValue
PaxSizeAttrOverflow
PayloadMismatch
PayloadTooLarge
PcpVersionUnsupported
PeerBanned
PeerBusy
PeerCapacity
PeerChoking
PeerDiscoveryUnsupported
PeerEvicted
PeerIdMismatch
PeerSlotBusy
PeerSlotIdle
PeriodicLossProgressStalled
PermissionDenied
PexConflictingPeer
PexDuplicatePeer
PexInvalidAddress
PexInvalidContacts
PexInvalidField
PexInvalidFlags
PexInvalidIndex
PexMessageTooLarge
PieceAlreadyDownloading
PieceAlreadyVerified
PieceIncomplete
PieceNotDownloading
PieceNotVerified
PieceUnavailable
PieceWindowFull
PipeBusy
PlainInfoHashForbidden
PlaintextOnWire
PortMappingNotRunning
PortMappingProbeTimeout
PortMappingProviderFailed
PortUnreachable
PrefixTooLarge
PrivateKeyMissing
PrivateKeyPublicMismatch
PrivateTorrent
ProcessAlreadyExec
ProcessFdQuotaExceeded
ProcessNotFound
ProcessOrphaned
ProcessResources
ProcessTerminated
ProhibitedTopicQuery
PromotionTimeout
ProtocolError
ProtocolFailure
ProtocolUnreachable
ProtocolUnsupportedByAddressFamily
ProtocolUnsupportedBySystem
ProxyHostnameUnresolved
ProxyRefused
ProxyRelayBusy
ProxyRequired
PublisherKeyMismatch
QueryTooLarge
QuestionMismatch
ReachedMaxEntries
ReadFailed
ReadOnlyFileSystem
RedirectRequiresResend
ReferralCycle
RejectionSamplingFailed
RelativeShebang
RelayAddressRequiresResolution
RelayEncodingFailed
RelayHostnameSource
RelayIdle
RelayOriginsFull
RepeatModeFirst
RequestTooLarge
RequestsFull
ReservedBitSet
ReservedBlock
ResolvConfParseFailed
ResourceLimitReached
ResponderInitialUnsupported
ResumeBitfieldRequiresResume
RingShuttingDown
RingShuttingDownOrAlreadyRegisteringFiles
RouteTableTooLarge
RouteTableUnavailable
RouteUnavailable
RsaPrivateKeyInconsistent
RsaPrivateKeyInvalid
RsaSignatureFault
RtcActionBudget
RtcAliasedBuffer
RtcBinaryRequired
RtcCanceled
RtcCanceledDataNotCleared
RtcChannelNotOpen
RtcChannelUnsupported
RtcClockMismatch
RtcClockUnsupported
RtcClosed
RtcDatagramBudget
RtcDatagramTooLarge
RtcDeadlineExtended
RtcDeadlineMismatch
RtcDeadlineRequired
RtcDiscoveryNotAnnounced
RtcDiscoveryNotConnected
RtcDownloadActionUnsupported
RtcDrainBudget
RtcDuplicateCancellation
RtcDuplicateSmallMessage
RtcEmptyDatagram
RtcEstablishBudget
RtcHandshakeNotConsumed
RtcHandshakeOutputMissing
RtcIceNotReady
RtcInspectExpectedDcep
RtcInspectExpectedInit
RtcInspectLimit
RtcInvalidConsumption
RtcInvalidDatagramBudget
RtcInvalidMessageLimit
RtcInvalidStream
RtcLocalBaseMissing
RtcLocalCandidateUnsupported
RtcLocalFingerprintMismatch
RtcLocalIceLiteUnsupported
RtcMessageTooLarge
RtcMissingSmallMessages
RtcNoBorrow
RtcPeerNotNegotiated
RtcPeerNotOffered
RtcPeerStarted
RtcProbeTimeout
RtcReceiveTooLarge
RtcReceiveWindowMismatch
RtcReceiveWrongStream
RtcRecordsFull
RtcReflexiveFamily
RtcRelayFamily
RtcResetDenied
RtcResetNotNegotiated
RtcResetUnsupported
RtcSctpChunkUnsupported
RtcSctpMtuUnsupported
RtcSelfPeer
RtcSendExpired
RtcSenderNotReady
RtcServerCookieRequired
RtcSocketUnbound
RtcSocketUnsupported
RtcStoreEmpty
RtcStoreRange
RtcStreamReadBudget
RtcTrackerClosed
RtcTrackerDisabled
RtcTrackerEndpointMismatch
RtcTrackerMessageBudget
RtcTrackerNotAnswered
RtcTrackerNotOffering
RtcTrackerNotWaiting
RtcTrackerOriginRejected
RtcTrackerProxyRequired
RtcTrackerRejectBudget
RtcTrackerRejected
RtcTrackerRequired
RtcTrackerScopeUnsupported
RtcTrackerUnavailable
RtcTrackerUnexpectedAnswer
RtcTrackerUnexpectedOffer
RtcUnexpectedChannel
RtcUnexpectedReceiveMessage
RtcUnexpectedSctpChunk
RtcUnexpectedServerCookie
RtcUnreachableBudget
RtcUnsupportedDatagram
SamAlreadyAccepting
SamCantReachPeer
SamConnectionClosed
SamDuplicatedDestination
SamDuplicatedId
SamEmptyLine
SamI2pError
SamInvalidId
SamInvalidKey
SamInvalidLine
SamInvalidOption
SamInvalidToken
SamKeyNotFound
SamLineTooLong
SamMissingField
SamMissingResult
SamNoVersion
SamPeerNotFound
SamTimeout
SamTooManyFields
SamUnexpectedReply
SamUnknownResult
SamVersionMismatch
SampleMaxStackOverflow
SampleStackNotSupported
SctpAbortReasonTooLarge
SctpAckBlocksFull
SctpAckUnsent
SctpAddressParameterForbidden
SctpAliasedBuffer
SctpAmbiguousTsn
SctpBorrowBusy
SctpCanceled
SctpChunksFull
SctpClockOverflow
SctpClockWentBackwards
SctpClosed
SctpCookieFromFuture
SctpCookieWrongBinding
SctpCookieWrongEndpoint
SctpDuplicateParameter
SctpEmptyData
SctpEmptyPacket
SctpFragmentConflict
SctpFragmentTooLarge
SctpHandshakeTimeout
SctpInvalidAckIndex
SctpInvalidBundle
SctpInvalidChecksum
SctpInvalidCookie
SctpInvalidDataFlags
SctpInvalidGap
SctpInvalidGeneration
SctpInvalidInitiateTag
SctpInvalidLength
SctpInvalidMtu
SctpInvalidParameter
SctpInvalidPort
SctpInvalidReceiverWindow
SctpInvalidStream
SctpInvalidStreamCount
SctpInvalidStreamSequence
SctpInvalidTimeout
SctpLoanExhausted
SctpMessageTooLarge
SctpMissingCookie
SctpNoBorrow
SctpNoPendingReset
SctpNotEstablished
SctpOutputBusy
SctpPacketTooLarge
SctpPacketsExhausted
SctpParametersFull
SctpParametersTooLarge
SctpPeerAborted
SctpReceiveBudgetExhausted
SctpReportsFull
SctpResetAckUnsent
SctpResetBudgetExhausted
SctpResetBusy
SctpResetConflictingReplay
SctpResetDeadline
SctpResetDenied
SctpResetDuplicateStream
SctpResetEmpty
SctpResetInvalidCombination
SctpResetInvalidResult
SctpResetNotNegotiated
SctpResetPending
SctpResetRetriesExhausted
SctpResetTooLarge
SctpResetUnexpectedTsn
SctpResetUnknownParameter
SctpRestartUnsupported
SctpRetriesExhausted
SctpSendBudgetExhausted
SctpSendDeadline
SctpSendQueueFull
SctpShutdownBudgetExhausted
SctpShutdownDeadline
SctpShutdownRetriesExhausted
SctpStaleBorrow
SctpStaleCookie
SctpStaleCookieExhausted
SctpTruncated
SctpUnexpectedChunk
SctpWrongPort
SctpWrongResetMask
SctpWrongVerificationTag
SdpAddressResolutionRequired
SdpAliasedBuffer
SdpAnswerMidMismatch
SdpAnswerSetupInvalid
SdpBundleMismatch
SdpBundleUnsupported
SdpCandidateAfterEnd
SdpCandidateComponentUnsupported
SdpCandidateCredentialsMismatch
SdpCandidateIndex
SdpCandidateKindUnsupported
SdpCandidateTransportUnsupported
SdpCandidatesFull
SdpDuplicateAttribute
SdpHostRelatedAddress
SdpIceLitePairUnsupported
SdpInvalidAddress
SdpInvalidAttribute
SdpInvalidCandidate
SdpInvalidConnection
SdpInvalidHeader
SdpInvalidLine
SdpInvalidNumber
SdpInvalidTcpType
SdpInvalidText
SdpInvalidToken
SdpLineLimit
SdpLineSizeLimit
SdpMediaRejected
SdpMediaUnsupported
SdpMissingConnection
SdpMissingCredentials
SdpMissingFingerprint
SdpMissingMedia
SdpMissingMid
SdpMissingSctpPort
SdpMissingSession
SdpMissingSetup
SdpMissingTcpType
SdpMultipleMediaUnsupported
SdpNoCandidates
SdpOfferSetupUnsupported
SdpRelatedAddressMissing
SdpRelatedAddressUnsupported
SdpSetupUnsupported
SdpSizeLimit
SdpTokenLimit
SdpTooLarge
SdpTruncatedLine
SectionOversize
SecurityViolation
SeedClosed
SeedFailed
SeedNotReady
SequenceBufferUndersize
ServerError
SignalInterrupt
SignatureVerificationFailed
SizeTooSmall
SkipZigTest
SlotBusy
SocketCreationFailed
SocketModeUnsupported
SocketNotBound
SocketNotListening
SocketUnconnected
SourceLengthMismatch
SourceNotVerified
SourceRangeInvalid
SqrtOfNegativeNumber
SslCertificateInvalid
SslCertificateNotString
SslCertificateTooLarge
SslPeerRequired
SslTorrentDuplicate
SslTorrentNameEmpty
SslTorrentServerNameInvalid
SslTorrentServerNameMissing
SslTorrentTableFull
SslTorrentUnknown
StalePeer
StaleUtpHandle
StaticElfFile
StreamTooLong
Streaming
StringNotFound
StunAliasedInput
StunAttributesFull
StunDatagramTooLarge
StunDuplicateIntegrity
StunInvalidAddress
StunInvalidCookie
StunInvalidFingerprint
StunInvalidIntegrity
StunInvalidLength
StunInvalidType
StunKeyTooLong
StunMissingFingerprint
StunMissingIntegrity
StunMissingKey
StunReservedAttribute
StunScopedAddress
StunTruncated
StunUnsupportedIntegrity
StunUnsupportedMethod
SubmissionQueueEntryInvalid
SubmissionQueueFull
SuccessfulEndOfStream
SwallowedOutOfMemoryError
SymLinkLoop
SynchronizationFailed
SyntaxError
SystemCannotYield
SystemFdQuotaExceeded
SystemOutdated
TagNotFound
TarComponentsOutsideStrippedPrefix
TarHeader
TarHeaderChksum
TarHeadersTooBig
TarInsufficientBuffer
TarNumericValueNegative
TarNumericValueTooBig
TarUnsupportedHeader
TargetTooSmall
Test
TestAcceptMissing
TestAcceptorNotStarted
TestAckMissing
TestAlreadyAccepting
TestAnnounceTimeout
TestBadCommand
TestBadSource
TestBridgeFull
TestCachedPolicyNotReady
TestCancellationMissing
TestCancellationTimeout
TestClosePolicyMissing
TestCloseTimeout
TestClosedAfterConnect
TestConnectionTimeout
TestDeadlineMissing
TestDrainMissing
TestDtlsNotConnected
TestEchoMismatch
TestExpectedApproxEqAbs
TestExpectedApproxEqRel
TestExpectedCancellation
TestExpectedEndsWith
TestExpectedEqual
TestExpectedError
TestExpectedLiveValues
TestExpectedNonNull
TestExpectedPortMapping
TestExpectedRejection
TestExpectedStartsWith
TestExpectedWriteFailure
TestFailed
TestFinMissing
TestFixture
TestFramingDidNotProgress
TestGateTimeout
TestHandoffMissing
TestHandshakeNotEstablished
TestHandshakeTimeout
TestIceNotConnected
TestInboundMissing
TestLeecherMissing
TestMessageTimeout
TestMissingApplication
TestMissingFence
TestMissingPeerLease
TestMissingRetry
TestMissingStreamPlan
TestMissingStreamWork
TestMissingUpdate
TestMissingWork
TestNoDatagram
TestNoMessage
TestNoReflexive
TestNoSession
TestNothingPicked
TestPacingBlocked
TestPacketCapacity
TestPeerStatsNotPublished
TestPendingMissing
TestPolicyNotIdle
TestProofMissing
TestQueryMissing
TestReaderNotStarted
TestRelayNeverFailed
TestRelayStillBusy
TestResendStalled
TestRetryBlocked
TestRootMissing
TestSeedNotListening
TestSeedsNotConcurrent
TestStartTimeout
TestStopNotStarted
TestUnexpected
TestUnexpectedAcceptedPeer
TestUnexpectedEcho
TestUnexpectedError
TestUnexpectedHash
TestUnexpectedMessage
TestUnexpectedPacket
TestUnexpectedPayload
TestUnexpectedPiece
TestUnexpectedPolicyWork
TestUnexpectedProgress
TestUnexpectedRange
TestUnexpectedReconnect
TestUnexpectedRequest
TestUnexpectedResult
TestUnexpectedSuccess
TestUnknownRoot
TestUpdateMissing
TestWaiterMissing
TftpError
ThreadQuotaExceeded
TickerRunning
TimeoutTooBig
TlsAlert
TlsAlertAccessDenied
TlsAlertBadCertificate
TlsAlertBadCertificateStatusResponse
TlsAlertBadRecordMac
TlsAlertCertificateExpired
TlsAlertCertificateRequired
TlsAlertCertificateRevoked
TlsAlertCertificateUnknown
TlsAlertDecodeError
TlsAlertDecryptError
TlsAlertHandshakeFailure
TlsAlertIllegalParameter
TlsAlertInappropriateFallback
TlsAlertInsufficientSecurity
TlsAlertInternalError
TlsAlertMissingExtension
TlsAlertNoApplicationProtocol
TlsAlertProtocolVersion
TlsAlertRecordOverflow
TlsAlertUnexpectedMessage
TlsAlertUnknown
TlsAlertUnknownCa
TlsAlertUnknownPskIdentity
TlsAlertUnrecognizedName
TlsAlertUnsupportedCertificate
TlsAlertUnsupportedExtension
TlsBadEndValue
TlsBadLength
TlsBadRecordMac
TlsBadRsaSignatureBitCount
TlsBadSignatureScheme
TlsBadStartValue
TlsCertificateNotVerified
TlsCertificateRequired
TlsDecodeError
TlsDecryptError
TlsDecryptFailure
TlsHostnameMismatch
TlsIdentityKeyMismatch
TlsIllegalParameter
TlsInitializationFailed
TlsRecordOverflow
TlsSequenceOverflow
TlsUnknownServerName
TlsUnsupportedVersion
TooBig
TooManyAnnounces
TooManyAssociations
TooManyBannedPeers
TooManyBlocks
TooManyBreakpoints
TooManyCandidates
TooManyDhtSearches
TooManyExtensions
TooManyHeaders
TooManyHttpRedirects
TooManyInterfaces
TooManyLocalDataHints
TooManyLsdHeaders
TooManyParentDirs
TooManyRecords
TooManyResolvers
TooManyTopicRoutes
TooManyTorrents
TopicAlreadyPresent
TopicItemMismatch
TopicMessageTooLarge
TopicMismatch
TrackerAliasedBuffer
TrackerBlocked
TrackerClockOverflow
TrackerClockRegressed
TrackerClosed
TrackerCounterRegressed
TrackerDenied
TrackerEntryTimeout
TrackerEventBorrowed
TrackerExchangeInvalidMessage
TrackerLengthForgotten
TrackerNegotiationTimeout
TrackerNoEvent
TrackerNoOffer
TrackerNotSeeding
TrackerPolicyExcluded
TrackerPolicyTooLarge
TrackerRejected
TrackerSessionClosed
TrackerSessionStarted
TrackerSignalBudgetExceeded
TrailingData
TrailingLsdData
TrailingPemData
TransactionMismatch
TransferFailed
TransferNotFinished
TransportDeadline
TransportDisabled
TreelessLiteralsFirst
Truncated
TruncatedAccepted
TruncatedElfFile
TruncatedFrameAccepted
TruncatedHybridAccepted
TruncatedInfoAccepted
TruncatedIntegralType
TruncatedLsdPacket
TruncatedMessage
TruncatedPacket
TruncatedPem
TruncatedReplyAccepted
TruncatedResponse
TruncatedSdpAccepted
TunnelNotSupported
TurnAddressFamily
TurnAliasedInput
TurnAllocationExpired
TurnAllocationLost
TurnAuthenticationFailed
TurnChallengeLimit
TurnClosed
TurnClosing
TurnDuplicateAttribute
TurnIcmpUnsupported
TurnIndicationIntegrity
TurnInvalidError
TurnInvalidLifetime
TurnInvalidTimeout
TurnMissingAttribute
TurnNotAllocated
TurnNotAuthenticated
TurnNotChallenge
TurnPacketsFull
TurnPasswordNegotiationUnsupported
TurnPayloadMismatch
TurnPayloadTooLarge
TurnPermissionDenied
TurnPermissionExpired
TurnPermissionMissing
TurnPermissionsFull
TurnRealmChanged
TurnReleaseFailed
TurnReleaseTimeout
TurnReservedAttribute
TurnSequenceExhausted
TurnServerRejected
TurnTimeout
TurnUnexpectedChallenge
TurnUnexpectedClass
TurnUnknownAttribute
TurnUnknownTransaction
TurnUnsupportedMethod
TurnWrongPeer
TurnWrongSource
UdpUnsupported
UnableToCreateSymLink
UnableToOpenElfFile
UnableToSpawnCCompiler
UnalignedMemory
Underflow
Unexpected
UnexpectedAcknowledgement
UnexpectedAction
UnexpectedAdmission
UnexpectedAnswer
UnexpectedBody
UnexpectedCharacter
UnexpectedConnection
UnexpectedDestination
UnexpectedDhtMessage
UnexpectedDrop
UnexpectedElement
UnexpectedEndOfInput
UnexpectedEndOfLiteralStream
UnexpectedEndOfStream
UnexpectedEngineFailure
UnexpectedExtension
UnexpectedExtraField
UnexpectedFastExtension
UnexpectedFilename
UnexpectedLsdInterfaceAccepted
UnexpectedMessage
UnexpectedOffer
UnexpectedOpCode
UnexpectedPeer
UnexpectedPeerMessage
UnexpectedPiece
UnexpectedRecipient
UnexpectedReject
UnexpectedRelay
UnexpectedRemainder
UnexpectedRemapFailure
UnexpectedRendezvousCount
UnexpectedReply
UnexpectedRepresentation
UnexpectedRequest
UnexpectedSecondSurrogateHalf
UnexpectedSubgroup
UnexpectedSuccess
UnexpectedTarget
UnexpectedTestMode
UnexpectedTestResult
UnexpectedToken
UnexpectedTrackerSignal
UnexpectedTransferFailure
UnexpectedUploadResponse
UnhandledBigDirectoryStream
UnhelpfulFile
Unimplemented
UnimplementedExpressionCall
UnimplementedOpcode
UnimplementedTypeConversion
UnimplementedTypedComparison
UnimplementedUserOpcode
UnknownAddressType
UnknownApplicationBinaryInterface
UnknownArchitecture
UnknownClient
UnknownCpuFeature
UnknownCpuModel
UnknownExpressionOpcode
UnknownField
UnknownHost
UnknownHostName
UnknownHttpMethod
UnknownMessageType
UnknownName
UnknownObjectFormat
UnknownOid
UnknownOperatingSystem
UnknownPDBVersion
UnknownPeer
UnknownQuery
UnknownTopicQuery
UnknownTorrent
UnknownTotalSystemMemory
UnknownTracker
UnmappedMemory
UnmatchingPDB
UnrecognizedFormat
UnrecognizedGnuLibCFileName
UnrecognizedVolume
UnrecoverableInvalidExe
UnrequestedBlock
UnresolvedScope
UnsafeAddressAccepted
UnsafeProgram
Unseekable
UnspecifiedBlockId
UnsuportedAbbrevEncoding
Unsupported
UnsupportedAddrSize
UnsupportedArchitecture
UnsupportedArrayElement
UnsupportedAugmentation
UnsupportedBlockId
UnsupportedBlockInfoRecord
UnsupportedClock
UnsupportedCompressionMethod
UnsupportedCryptoProvide
UnsupportedCryptoSelection
UnsupportedDebugInfo
UnsupportedDwarfVersion
UnsupportedEncoding
UnsupportedFeature
UnsupportedFlags
UnsupportedMandatoryOption
UnsupportedOperation
UnsupportedPemLabel
UnsupportedPieceLength
UnsupportedPrivateKey
UnsupportedRegister
UnsupportedReparsePointType
UnsupportedRsaPrivateKey
UnsupportedScheme
UnsupportedService
UnsupportedTarget
UnsupportedUriScheme
UnsupportedVersion
Unused
UploadRequiresReject
UploadsFull
UpnpGatewayNotFound
UpnpMappingAttemptsExhausted
UpnpPortConflict
UpnpRandomExhausted
UriMissingHost
UrlDataTooLarge
UserFdQuotaExceeded
UserMarkQuotaExceeded
UserNotFound
Utf16InvalidStartCodeUnit
Utf8CannotEncodeSurrogateHalf
Utf8CodepointTooLarge
Utf8EncodesSurrogateHalf
Utf8ExpectedContinuation
Utf8InvalidStartByte
Utf8OverlongEncoding
UtpAddressFamilyMismatch
UtpClockBackwards
UtpConnectionCollision
UtpDialClaimed
UtpMuxAlreadyRunning
UtpMuxBusy
UtpMuxClosed
UtpMuxFull
UtpPeerCanceled
UtpTransportCapacity
ValueNameNotFound
ValueTooLong
VersionTooLong
VolumeCorrupted
VolumeFull
WeakParameters
WeakPublicKey
WebSocketAcceptMismatch
WebSocketAliasedBuffer
WebSocketBorrowed
WebSocketBytesFull
WebSocketClosed
WebSocketConnectionTruncated
WebSocketControlBudgetFull
WebSocketDuplicateHeader
WebSocketExtensionsUnsupported
WebSocketFragmentsFull
WebSocketFrameTooLarge
WebSocketFramesFull
WebSocketHeaderTooLarge
WebSocketIncomplete
WebSocketInvalidClose
WebSocketInvalidControl
WebSocketInvalidLength
WebSocketInvalidUpgrade
WebSocketInvalidUtf8
WebSocketMaskedServer
WebSocketMessageTooLarge
WebSocketNonCanonicalLength
WebSocketNotBorrowed
WebSocketOpcodeUnsupported
WebSocketReservedBits
WebSocketStatusRejected
WebSocketSubprotocolUnsupported
WebSocketUnexpectedContinuation
WebSocketUnexpectedData
WebSocketUpgradeBodyUnsupported
WebSocketUrlTooLarge
WebSocketWorkspaceChanged
WebSocketWritePlatformUnsupported
WebseedEngineObservationTimeout
WebseedUnavailable
WebseedsChanged
WindowOversize
WindowSizeUnknown
WindowTooSmall
WindowsSdkNotFound
WorkerBusy
WorkersNotIdle
WouldBlock
WouldExceedMaximumResidentSetSize
WriteFailed
WriteProtected
WrongChecksum
WrongConnectionId
WrongGzipChecksum
WrongGzipSize
WrongStoredBlockNlen
WrongType
WrongZlibChecksum
XmlDeclarationForbidden
XmlEntityForbidden
ZeroconfResponseRejected
ZigIsTheCCompiler
Zip64CentralDirectoryOffsetMismatch
Zip64CentralDirectorySizeMismatch
Zip64RecordCountTotalMismatch
ZipBadCd64Size
ZipBadCdOffset
ZipBadDirectorySize
ZipBadEndRecord64Sig
ZipBadExtraFieldSize
ZipBadFileOffset
ZipBadFilename
ZipBadLocatorSig
ZipCdOversized
ZipCdUndersized
ZipDecompressTruncated
ZipDiskRecordCountTooLarge
ZipEncryptionUnsupported
ZipEndRecord64SizeTooSmall
ZipEndRecord64UnhandledExtraData
ZipFilenameHasBackslash
ZipInsufficientBuffer
ZipInvalid
ZipMismatchCompLen
ZipMismatchCrc32
ZipMismatchFilenameLen
ZipMismatchFlags
ZipMismatchModDate
ZipMismatchModTime
ZipMismatchUncompLen
ZipMismatchVersionNeeded
ZipMultiDiskUnsupported
ZipNoEndRecord
ZipTruncated
ZipUnsupportedVersion
ZipUnsupportedZip64DiskCount
SharedSocketBusy
SharedSocketUnavailable
SharedSocketRelayed
TestExpectedPeer
UnresolvedAddress
WebseedUnresolved
ActiveTransfersAboveLoaded
ClientVersionTooLong
InvalidIdentitySettings
SocketOptionUnavailable
ThreadLimitReached
ProxyUdpAssociateFailed
IdnaHostnameRejected
TrackerAnnounceLimited
UnknownAssociation
UnsolicitedSource
UdpNetworkError
RelayUnavailable
DhtRelayNotReopened
SeedNotListening
ExpectedTargetDial
MissingHolepunchConnect
RelaySeedFailed
EngineCloseTooSlow
PortMappingStopHung
PortMappingStopTooSlow
PortMappingUpdateTooSlow
RtcReofferTooSlow
TransferEndedEarly
JobCapacityExceeded
TestBufferTooSmall
TestPacingStall
TestRetransmissionMissing
StreamStorageUnavailable
Alpha
Beta
Gamma
SsrfRejected
TestPeerErrorTimeout
TestTransferCorrupted
TestTransferTimeout
HybridInconsistent
LocalTransferFailure
TestSlotMissing
PeerTimeout`;
let names: readonly ErrorCode[] | null = null;

export function error_code_names(): readonly ErrorCode[] {
    names ??= Object.freeze(names_text.split("\n") as ErrorCode[]);
    return names;
}

export function error_code_at(status: number): ErrorCode | undefined {
    return error_code_names()[status - 1];
}

export function error_code_named(value: unknown): ErrorCode | undefined {
    return error_code_names().find((name) => name === value);
}
