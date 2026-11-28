export const browser_transfer_capabilities: Readonly<{
    arbitrary_tcp: false;
    arbitrary_udp: false;
    durable_resume: true;
    file_selection: false;
    hybrid_transfer: false;
    magnet_metadata: true;
    pause_resume: false;
    peers_per_instance_max: 1;
    public_v1_download: true;
    public_v1_seed: true;
    streaming_priorities: false;
    v2_transfer: false;
    verified_read: true;
}> = Object.freeze({
    arbitrary_tcp: false,
    arbitrary_udp: false,
    durable_resume: true,
    file_selection: false,
    hybrid_transfer: false,
    magnet_metadata: true,
    pause_resume: false,
    peers_per_instance_max: 1,
    public_v1_download: true,
    public_v1_seed: true,
    streaming_priorities: false,
    v2_transfer: false,
    verified_read: true,
});
