const std = @import("std");
const builtin = @import("builtin");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    _ = init;
    var runtime: zigtorrent.io_runtime.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const before = runtime.pool.snapshot();
    for (0..32) |_| try exchange(runtime.io());
    try runtime.quiesce();
    const after = runtime.pool.snapshot();
    if (after.used != 0 or after.denied != 0) return error.PoolAuditFailed;
    try write_audit(runtime.io(), before, after);
}

fn write_audit(
    io: Io,
    before: zigtorrent.io_pool.Snapshot,
    after: zigtorrent.io_pool.Snapshot,
) !void {
    var output: [1024]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &output);
    try writer.interface.print(
        "{{\"zig\":\"{s}\",\"os\":\"{s}\",\"arch\":\"{s}\"," ++
            "\"workers\":{d},\"worker_stack_requested_bytes\":{d}," ++
            "\"runtime_struct_bytes\":{d},\"core_workspace_bytes\":{d}," ++
            "\"native_engine_struct_bytes\":{d},\"magnet_workspace_bytes\":{d}," ++
            "\"seed_service_workspace_bytes\":{d},\"tracker_workspace_bytes\":{d}," ++
            "\"download_tracker_workspace_bytes\":{d},\"dht_workspace_bytes\":{d}," ++
            "\"dht_announce_workspace_bytes\":{d}," ++
            "\"seed_peer_workspace_bytes\":{d},\"seed_connections_max\":{d}," ++
            "\"swarm_workspace_bytes\":{d},\"peer_workspace_bytes\":{d}," ++
            "\"connections_per_transfer_max\":{d}," ++
            "\"pex_candidates_bytes\":{d},\"pex_parser_bytes_per_peer\":{d}," ++
            "\"pex_publish_state_bytes\":{d},\"pex_live_snapshot_bytes\":{d}," ++
            "\"storage_workspace_bytes\":{d}," ++
            "\"stream_state_bytes\":{d},\"native_read_scratch_bytes\":{d}," ++
            "\"native_binding_result_bytes\":{d},",

        .{
            builtin.zig_version_string,
            @tagName(builtin.os.tag),
            @tagName(builtin.cpu.arch),
            zigtorrent.io_runtime.workers_max,
            zigtorrent.io_runtime.worker_stack_bytes,
            @sizeOf(zigtorrent.io_runtime.Runtime),
            @sizeOf(zigtorrent.tcp.Workspace),
            @sizeOf(zigtorrent.engine.Engine),
            @sizeOf(zigtorrent.magnet_download.Workspace),
            @sizeOf(zigtorrent.seed.Workspace),
            @sizeOf(zigtorrent.tracker_announcer.Workspace),
            @sizeOf(zigtorrent.download_tracker.Workspace),
            @sizeOf(zigtorrent.dht_lookup.Workspace),
            @sizeOf(zigtorrent.dht_announcer.Workspace),
            @sizeOf(zigtorrent.seed.PeerWorkspace),
            zigtorrent.seed.active_connections_max,
            @sizeOf(zigtorrent.swarm.Workspace),
            @sizeOf(zigtorrent.swarm.PeerWorkspace),
            zigtorrent.swarm.workers_max,
            @sizeOf(zigtorrent.peer_candidates.Pool),
            zigtorrent.swarm.extension_nodes_max * @sizeOf(zigtorrent.bencode.Node),
            @sizeOf(zigtorrent.peer_pex_publish.State),
            @sizeOf(zigtorrent.peer_pex_publish.Snapshot),
            @sizeOf(zigtorrent.storage_files.Workspace),
            @sizeOf(zigtorrent.stream.Live),
            zigtorrent.tcp.piece_bytes_max,
            24 + zigtorrent.metadata_abi.source_bytes_max +
                zigtorrent.metadata_abi.output_bytes_max,
        },
    );
    try write_creation_audit(&writer.interface);
    try write_transfer_audit(&writer.interface);
    try write_incoming_audit(&writer.interface);
    try write_stream_audit(&writer.interface);
    try write_local_availability_audit(&writer.interface);
    try write_metadata_audit(&writer.interface);
    try write_dht_server_audit(&writer.interface);
    try write_utp_audit(&writer.interface);
    try write_binding_audit(&writer.interface);
    try write_pool_audit(&writer.interface, before, after);
    try writer.interface.flush();
}

fn write_local_availability_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"global_availability_bitmap_bytes_max\":{d}," ++
            "\"global_availability_abi_bytes_max\":{d}," ++
            "\"global_availability_snapshot_struct_bytes\":{d},",
        .{
            zigtorrent.seed_availability.bytes_max,
            zigtorrent.availability_bindings.output_bytes_max,
            @sizeOf(zigtorrent.local_availability.Snapshot),
        },
    );
}

fn write_metadata_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"metainfo_info_bytes_max\":{d},\"metainfo_envelope_bytes_max\":{d}," ++
            "\"metainfo_export_abi_bytes_max\":{d},\"metainfo_import_request_bytes_max\":{d}," ++
            "\"metainfo_envelope_depth_max\":{d},\"tracker_catalog_struct_bytes\":{d}," ++
            "\"metainfo_native_v2_bundle_bytes_max\":{d},\"metainfo_view_struct_bytes\":{d},",
        .{
            zigtorrent.torrent_envelope.info_bytes_max,
            zigtorrent.torrent_envelope.bytes_max,
            zigtorrent.torrent_export_bindings.header_bytes + zigtorrent.torrent_envelope.bytes_max,
            zigtorrent.torrent_export_bindings.request_bytes_max,
            zigtorrent.torrent_envelope.envelope_depth_max,
            @sizeOf(zigtorrent.tracker_tiers.Catalog),
            zigtorrent.torrent_v2.source_bytes_max,
            @sizeOf(zigtorrent.torrent_envelope.View),
        },
    );
}

fn write_incoming_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"incoming_manager_bytes\":{d},\"combined_connections_per_transfer_max\":{d}," ++
            "\"seed_receive_state_bytes\":{d},\"seed_haves_per_turn_max\":{d}," ++
            "\"worker_stacks_requested_total_bytes\":{d},",
        .{
            @sizeOf(zigtorrent.incoming_seed.Manager),
            zigtorrent.seed_monitor.combined_connections_max,
            @sizeOf(zigtorrent.seed_receive.Receiver),
            zigtorrent.seed_receive.haves_per_turn_max,
            zigtorrent.io_runtime.workers_max * zigtorrent.io_runtime.worker_stack_bytes,
        },
    );
}

fn write_stream_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"stream_reservations_per_transfer_max\":{d}," ++
            "\"stream_fences_per_transfer_max\":{d}," ++
            "\"stream_reservation_pool_bytes\":{d},\"stream_fence_pool_bytes\":{d}," ++
            "\"stream_control_bytes\":{d},\"stream_plan_bytes\":{d}," ++
            "\"stream_masks_per_transfer_bytes\":{d},\"stream_plan_stage_stack_bytes\":{d},",
        .{
            zigtorrent.stream_reservations.entries_max,
            zigtorrent.stream_fences.entries_max,
            @sizeOf(zigtorrent.stream_reservations.Pool),
            @sizeOf(zigtorrent.stream_fences.Pool),
            @sizeOf(zigtorrent.stream_control.Control),
            @sizeOf(zigtorrent.stream_plan.Plan),
            2 * zigtorrent.stream_plan.bytes_max,
            3 * zigtorrent.stream_plan.bytes_max,
        },
    );
}

fn write_binding_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"bun_ffi_bridge_reserved_bytes\":{d},\"node_api_bridge_reserved_bytes\":{d}," ++
            "\"binding_slots_per_backend\":{d},\"binding_slot_input_bytes\":{d}," ++
            "\"binding_slot_output_bytes\":{d},\"file_policy_controller_bytes\":{d},",
        .{
            zigtorrent.ffi_async.storage_bytes,
            zigtorrent.node_async.storage_bytes,
            zigtorrent.ffi_async.requests_max,
            zigtorrent.engine_abi.request_bytes_max,
            zigtorrent.engine_abi.output_bytes_max,
            @sizeOf(zigtorrent.file_policy.Controller),
        },
    );
}

fn write_creation_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"creation_workspace_bytes\":{d},\"creation_job_bytes\":{d}," ++
            "\"creation_input_bytes_max\":{d},\"creation_output_bytes_max\":{d}," ++
            "\"creation_files_max\":{d},\"creation_directories_max\":{d}," ++
            "\"native_binding_storage_bytes\":{d},",
        .{
            @sizeOf(zigtorrent.torrent_create_files.Workspace),
            @sizeOf(zigtorrent.torrent_creation.Job),
            zigtorrent.torrent_creation.input_bytes_max,
            zigtorrent.torrent_create_files.output_bytes_max,
            zigtorrent.torrent_create.files_max,
            zigtorrent.torrent_create_files.directories_max,
            zigtorrent.engine_abi.storage_bytes,
        },
    );
}

fn write_transfer_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"native_transfers_default\":{d},\"native_transfers_capacity_max\":{d},",
        .{ zigtorrent.engine.transfers_max, zigtorrent.engine.transfers_capacity_max },
    );
    try writer.print(
        "\"download_upload_cache_bytes\":{d},\"upload_block_bytes_per_peer\":{d}," ++
            "\"haves_per_turn_max\":{d},\"peer_availability_bytes\":{d}," ++
            "\"piece_scheduler_bytes\":{d},\"http_tracker_workspace_bytes\":{d}," ++
            "\"certificate_chain_workspace_bytes\":{d}," ++
            "\"download_tracker_service_bytes\":{d}," ++
            "\"tls_client_workspace_bytes\":{d},\"tls_connection_bytes\":{d}," ++
            "\"v2_download_workspace_bytes\":{d},\"v2_storage_workspace_bytes\":{d}," ++
            "\"v2_resolve_workspace_bytes\":{d},\"v2_metadata_workspace_bytes\":{d}," ++
            "\"v2_magnet_workspace_bytes\":{d},\"v2_seed_workspace_bytes\":{d}," ++
            "\"v2_seed_peer_workspace_bytes\":{d},",
        .{
            @sizeOf(zigtorrent.download_upload.Workspace),
            zigtorrent.peer_message.block_bytes_max,
            zigtorrent.swarm.haves_per_turn_max,
            @sizeOf(zigtorrent.peer_availability.Workspace),
            @sizeOf(zigtorrent.piece_scheduler.Scheduler),
            @sizeOf(zigtorrent.tracker_http_client.Workspace),
            @sizeOf(zigtorrent.certificate_chain.Workspace),
            @sizeOf(zigtorrent.download_tracker.Service),
            @sizeOf(zigtorrent.tls_client.Workspace),
            @sizeOf(zigtorrent.tls_client.Connection),
            @sizeOf(zigtorrent.v2_download.Workspace),
            @sizeOf(zigtorrent.v2_storage.Workspace),
            @sizeOf(zigtorrent.v2_resolve.Workspace),
            @sizeOf(zigtorrent.metadata_download.Workspace),
            @sizeOf(zigtorrent.v2_magnet.Workspace),
            @sizeOf(zigtorrent.v2_seed.Workspace),
            @sizeOf(zigtorrent.v2_seed.PeerWorkspace),
        },
    );
}

fn write_dht_server_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"dht_server_workspace_bytes\":{d},\"dht_server_store_bytes\":{d}," ++
            "\"dht_server_protocol_workspace_bytes\":{d},\"dht_server_quota_bytes\":{d}," ++
            "\"dht_routing_table_bytes\":{d},\"dht_routing_session_bytes\":{d}," ++
            "\"dht_routing_workspace_bytes\":{d},\"dht_routing_cache_store_bytes\":{d},",
        .{
            @sizeOf(zigtorrent.dht_server.Workspace),
            @sizeOf(zigtorrent.dht_server_store.Store),
            @sizeOf(zigtorrent.dht_server_protocol.Workspace),
            @sizeOf(zigtorrent.dht_server_quota.Quota),
            @sizeOf(zigtorrent.dht_routing_table.Table),
            @sizeOf(zigtorrent.dht_routing_session.Session),
            @sizeOf(zigtorrent.dht_routing_session.Workspace),
            @sizeOf(zigtorrent.dht_routing_store.Store),
        },
    );
}

fn write_utp_audit(writer: *Io.Writer) !void {
    try writer.print(
        "\"utp_connection_workspace_bytes\":{d},\"utp_connection_bytes\":{d}," ++
            "\"utp_stream_workspace_bytes\":{d},\"utp_stream_bytes\":{d}," ++
            "\"utp_multiplexer_bytes\":{d},\"utp_seed_workspace_bytes\":{d}," ++
            "\"utp_download_workspace_bytes\":{d},\"utp_endpoints_max\":{d}," ++
            "\"utp_queue_packets_max\":{d},\"utp_tombstones_max\":{d}," ++
            "\"utp_tombstone_replies_max\":{d},\"utp_pending_connections_max\":{d},",
        .{
            @sizeOf(zigtorrent.utp_connection.Workspace),
            @sizeOf(zigtorrent.utp_connection.Connection),
            @sizeOf(zigtorrent.utp_stream.Workspace),
            @sizeOf(zigtorrent.utp_stream.Stream),
            @sizeOf(zigtorrent.utp_multiplexer.Multiplexer),
            @sizeOf(zigtorrent.utp_seed.Workspace),
            @sizeOf(zigtorrent.utp_download.Workspace),
            zigtorrent.utp_multiplexer.endpoints_max,
            zigtorrent.utp_multiplexer.queue_packets_max,
            zigtorrent.utp_multiplexer.tombstones_max,
            zigtorrent.utp_multiplexer.tombstone_replies_max,
            zigtorrent.utp_multiplexer.pending_connections_max,
        },
    );
}

fn write_pool_audit(
    writer: *Io.Writer,
    before: zigtorrent.io_pool.Snapshot,
    after: zigtorrent.io_pool.Snapshot,
) !void {
    try writer.print(
        "\"pool_reserved_bytes\":{d},\"pool_slots\":{d}," ++
            "\"slot_bytes\":{d},\"tcp_exchanges\":32," ++
            "\"slot_acquires_after_startup\":{d},\"slot_releases_after_startup\":{d}," ++
            "\"slot_peak_including_startup\":{d},\"request_bytes_max\":{d}," ++
            "\"slots_in_use\":{d},\"denied\":{d}}}\n",
        .{
            zigtorrent.io_pool.slots_max * zigtorrent.io_pool.slot_bytes,
            zigtorrent.io_pool.slots_max,
            zigtorrent.io_pool.slot_bytes,
            after.calls - before.calls,
            after.releases - before.releases,
            after.used_max,
            after.requested_bytes_max,
            after.used,
            after.denied,
        },
    );
}

fn exchange(io: Io) !void {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromSeconds(1),
    } };
    const client = try zigtorrent.tcp_deadline.connect(io, server.socket.address, timeout);
    defer client.close(io);
    const remote = try zigtorrent.tcp_deadline.accept(io, &server, timeout);
    defer remote.close(io);
    var send_buffer: [32]u8 = undefined;
    var receive_buffer: [32]u8 = undefined;
    const layout = zigtorrent.peer_message.Layout{
        .piece_count = 1,
        .piece_length_bytes = 1,
        .last_piece_length_bytes = 1,
    };
    const sender = zigtorrent.tcp.Channel{
        .network = .{ .io = io, .stream = client, .timeout = timeout.toDeadline(io) },
        .frame = &send_buffer,
        .layout = layout,
    };
    const receiver = zigtorrent.tcp.Channel{
        .network = .{ .io = io, .stream = remote, .timeout = timeout.toDeadline(io) },
        .frame = &receive_buffer,
        .layout = layout,
    };
    try sender.send(.keepalive);
    if (try receiver.receive() != .keepalive) return error.UnexpectedMessage;
}
