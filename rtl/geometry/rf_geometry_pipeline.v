`timescale 1ns/1ps
`include "rf_defs.vh"

// Generic 3D Mesh-to-Projected-Triangle Hardware Pipeline.
// Reads arbitrary indexed triangle meshes via a clean pull interface:
//   1. Latches model/camera transforms and mesh counts on frame_tick.
//   2. Transforms all vertices (Model -> Camera -> Weak-Perspective Projection)
//      into the inactive bank of rf_vertex_buffer.
//   3. Publishes the projected vertex bank atomically.
//   4. Iterates triangles, fetches 3 projected vertices, performs configurable
//      backface culling, and emits surviving triangles over RF_TRI_SOURCE_PORTS.
//
// Compatible with combinational ROM (MESH_READ_LATENCY=0) or synchronous BRAM
// (MESH_READ_LATENCY=1) mesh sources.
module rf_geometry_pipeline #(
    parameter VERTEX_ADDR_BITS  = 10,
    parameter TRI_ADDR_BITS     = 10,
    parameter MESH_READ_LATENCY = 0,
    parameter PIPELINED         = 1,
    parameter CULL_MODE         = `RF_CULL_BACK_CCW,
    parameter CAMERA_DISTANCE   = 2048,
    parameter SCALE_NUM         = 72,
    parameter SCALE_DEN         = 100,
    parameter PREP_CYCLE_LIMIT  = 144000
) (
    input  wire clk,
    input  wire rst,
    input  wire frame_tick,

    // Per-frame transform parameters (latched on frame_tick when idle)
    input  wire [9*`RF_COEFF_WIDTH-1:0]      model_matrix,
    input  wire signed [`RF_COORD_WIDTH-1:0] model_tx, model_ty, model_tz,
    input  wire [9*`RF_COEFF_WIDTH-1:0]      camera_matrix,
    input  wire signed [`RF_COORD_WIDTH-1:0] camera_tx, camera_ty, camera_tz,

    // Mesh geometry descriptor (latched on frame_tick when idle)
    input  wire [VERTEX_ADDR_BITS:0]         mesh_vertex_count,
    input  wire [TRI_ADDR_BITS:0]            mesh_tri_count,

    // Generic Vertex Read Port
    output reg  [VERTEX_ADDR_BITS-1:0]       vtx_addr,
    input  wire signed [`RF_COORD_WIDTH-1:0] vtx_x, vtx_y, vtx_z,

    // Generic Triangle Index Read Port
    output reg  [TRI_ADDR_BITS-1:0]          tri_addr,
    input  wire [VERTEX_ADDR_BITS-1:0]       tri_i0, tri_i1, tri_i2,
    input  wire [`RF_MAT_WIDTH-1:0]          tri_in_material,
    input  wire [`RF_ATTR_WIDTH-1:0]         tri_in_attr,

    // Status
    output wire busy,
    output reg  prep_timeout,

    // Standard Projected Triangle Output Stream
    `RF_TRI_SOURCE_PORTS
);
    localparam CW = `RF_COORD_WIDTH;
    localparam VW = 3 * CW;

    // Settle cycles from address presentation to valid stage output:
    // Vertex: local_q (1) + model (3) + camera (3) + MESH_READ_LATENCY
    localparam [3:0] VTX_SETTLE = PIPELINED ? (4'd7 + MESH_READ_LATENCY[3:0]) : MESH_READ_LATENCY[3:0];
    // Triangle: vertex_buffer BRAM (1) + face_cull (2) + MESH_READ_LATENCY
    localparam [3:0] TRI_SETTLE = PIPELINED ? (4'd3 + MESH_READ_LATENCY[3:0]) : MESH_READ_LATENCY[3:0];

    localparam [3:0]
        S_IDLE      = 4'd0,
        S_VTX_START = 4'd1,
        S_VTX_PIPE  = 4'd2,
        S_VTX_WAIT  = 4'd3,
        S_PUBLISH   = 4'd4,
        S_TRI_WAIT  = 4'd5,
        S_TRI_SCAN  = 4'd6,
        S_SEND_LAST = 4'd7,
        S_WAIT_DONE = 4'd8;

    reg [3:0] state;
    reg [3:0] settle;
    reg [31:0] prep_cycles;

    // Frame-latched transforms and counts
    reg [9*`RF_COEFF_WIDTH-1:0] model_mat_f, cam_mat_f;
    reg signed [CW-1:0] model_tx_f, model_ty_f, model_tz_f;
    reg signed [CW-1:0] cam_tx_f, cam_ty_f, cam_tz_f;
    reg [VERTEX_ADDR_BITS:0] vtx_count_f;
    reg [TRI_ADDR_BITS:0]    tri_count_f;

    // Input isolation registers for timing closure
    reg signed [CW-1:0] local_x_q, local_y_q, local_z_q;
    always @(posedge clk) begin
        local_x_q <= vtx_x;
        local_y_q <= vtx_y;
        local_z_q <= vtx_z;
    end

    wire signed [CW-1:0] world_x, world_y, world_z;
    wire signed [CW-1:0] cam_x, cam_y, cam_z;
    wire signed [CW-1:0] proj_x, proj_y, proj_z;
    wire proj_valid;

    wire admit_frame = (state == S_IDLE) && frame_tick;
    wire preparing   = (state == S_VTX_START) || (state == S_VTX_PIPE) ||
                       (state == S_VTX_WAIT)  || (state == S_PUBLISH);
    wire timeout     = preparing && (prep_cycles >= PREP_CYCLE_LIMIT);

    assign busy = (state != S_IDLE);

    rf_mat3_mul #(.PIPELINED(PIPELINED)) u_model (
        .clk(clk),
        .in_x(PIPELINED ? local_x_q : vtx_x),
        .in_y(PIPELINED ? local_y_q : vtx_y),
        .in_z(PIPELINED ? local_z_q : vtx_z),
        .matrix(model_mat_f),
        .tx(model_tx_f), .ty(model_ty_f), .tz(model_tz_f),
        .out_x(world_x), .out_y(world_y), .out_z(world_z)
    );

    rf_mat3_mul #(.PIPELINED(PIPELINED)) u_camera (
        .clk(clk),
        .in_x(world_x), .in_y(world_y), .in_z(world_z),
        .matrix(cam_mat_f),
        .tx(cam_tx_f), .ty(cam_ty_f), .tz(cam_tz_f),
        .out_x(cam_x), .out_y(cam_y), .out_z(cam_z)
    );

    wire proj_start = PIPELINED ? ((state == S_VTX_PIPE) && (settle == VTX_SETTLE))
                                : ((state == S_VTX_START) && (MESH_READ_LATENCY == 0)) ||
                                  ((state == S_VTX_PIPE)  && (settle == VTX_SETTLE));

    rf_perspective_proj #(
        .CAMERA_DISTANCE(CAMERA_DISTANCE),
        .SCALE_NUM(SCALE_NUM),
        .SCALE_DEN(SCALE_DEN)
    ) u_proj (
        .clk(clk),
        .rst(rst || timeout),
        .start(proj_start),
        .camera_x(cam_x), .camera_y(cam_y), .camera_z(cam_z),
        .busy(),
        .screen_x(proj_x), .screen_y(proj_y), .depth(proj_z),
        .project_valid(proj_valid)
    );

    wire write_vertex = (state == S_VTX_WAIT) && proj_valid && !timeout;
    wire [VW-1:0] v0, v1, v2;
    wire vbuf_ready;

    rf_vertex_buffer #(
        .ADDRESS_BITS(VERTEX_ADDR_BITS),
        .REGISTERED_READ(PIPELINED)
    ) u_vbuf (
        .clk(clk),
        .rst(rst),
        .publish((state == S_PUBLISH) && !timeout),
        .write_enable(write_vertex),
        .write_index(vtx_addr),
        .write_vertex({proj_x, proj_y, proj_z}),
        .index0(tri_i0), .index1(tri_i1), .index2(tri_i2),
        .vertex0(v0), .vertex1(v1), .vertex2(v2),
        .scene_ready(vbuf_ready)
    );

    wire visible;
    wire signed [`RF_AREA_WIDTH-1:0] cull_area;
    rf_face_cull #(
        .PIPELINED(PIPELINED),
        .CULL_MODE(CULL_MODE)
    ) u_cull (
        .clk(clk),
        .tri_x0(v0[3*CW-1:2*CW]), .tri_y0(v0[2*CW-1:CW]),
        .tri_x1(v1[3*CW-1:2*CW]), .tri_y1(v1[2*CW-1:CW]),
        .tri_x2(v2[3*CW-1:2*CW]), .tri_y2(v2[2*CW-1:CW]),
        .visible(visible),
        .signed_area(cull_area)
    );

    // For CULL_MODE == RF_CULL_NONE or CW triangles, ensure CCW output winding
    // for downstream triangle_setup by swapping v1 and v2 when signed_area > 0.
    wire swap_winding = !cull_area[`RF_AREA_WIDTH-1];
    wire [VW-1:0] out_v1 = swap_winding ? v2 : v1;
    wire [VW-1:0] out_v2 = swap_winding ? v1 : v2;

    reg [`RF_TRI_PAYLOAD_W-1:0] pending;
    reg pending_valid;
    wire offer_ready;

    wire offer_valid = (state == S_SEND_LAST) ||
                       (vbuf_ready && (state == S_TRI_SCAN) && visible && pending_valid);
    wire advance     = !visible || !pending_valid || offer_ready;

    rf_tri_stream u_stream (
        .clk(clk), .rst(rst),
        .offer_valid(offer_valid),
        .offer_ready(offer_ready),
        .offer_last(state == S_SEND_LAST),
        .offer_empty((state == S_SEND_LAST) && !pending_valid),
        .offer_payload(pending),
        .tri_valid(tri_valid),
        .tri_ready(tri_ready),
        .tri_frame_done(tri_frame_done),
        .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
        .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
        .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
        .tri_material(tri_material), .tri_attr(tri_attr)
    );

    wire [VERTEX_ADDR_BITS:0] vtx_last_idx = vtx_count_f - 1'b1;
    wire [TRI_ADDR_BITS:0]    tri_last_idx = tri_count_f - 1'b1;

    always @(posedge clk) begin
        if (rst) begin
            state         <= S_IDLE;
            settle        <= 4'd0;
            prep_cycles   <= 32'd0;
            prep_timeout  <= 1'b0;
            vtx_addr      <= {VERTEX_ADDR_BITS{1'b0}};
            tri_addr      <= {TRI_ADDR_BITS{1'b0}};
            pending       <= {`RF_TRI_PAYLOAD_W{1'b0}};
            pending_valid <= 1'b0;
            model_mat_f   <= `RF_IDENTITY_MAT3;
            cam_mat_f     <= `RF_CAMERA_OBLIQUE_60_MAT3;
            model_tx_f    <= 0; model_ty_f <= 0; model_tz_f <= 0;
            cam_tx_f      <= 0; cam_ty_f   <= 0; cam_tz_f   <= 0;
            vtx_count_f   <= 0;
            tri_count_f   <= 0;
        end else if (timeout) begin
            state         <= S_IDLE;
            pending_valid <= 1'b0;
            prep_timeout  <= 1'b1;
        end else begin
            prep_timeout <= 1'b0;
            if (preparing)
                prep_cycles <= prep_cycles + 32'd1;

            case (state)
                S_IDLE: begin
                    if (admit_frame) begin
                        model_mat_f   <= model_matrix;
                        model_tx_f    <= model_tx;
                        model_ty_f    <= model_ty;
                        model_tz_f    <= model_tz;
                        cam_mat_f     <= camera_matrix;
                        cam_tx_f      <= camera_tx;
                        cam_ty_f      <= camera_ty;
                        cam_tz_f      <= camera_tz;
                        vtx_count_f   <= mesh_vertex_count;
                        tri_count_f   <= mesh_tri_count;
                        vtx_addr      <= {VERTEX_ADDR_BITS{1'b0}};
                        tri_addr      <= {TRI_ADDR_BITS{1'b0}};
                        pending_valid <= 1'b0;
                        prep_cycles   <= 32'd0;
                        settle        <= 4'd0;
                        if (mesh_vertex_count == 0 || mesh_tri_count == 0)
                            state <= S_SEND_LAST;
                        else
                            state <= S_VTX_START;
                    end
                end

                S_VTX_START: begin
                    settle <= 4'd0;
                    if (PIPELINED || MESH_READ_LATENCY > 0)
                        state <= S_VTX_PIPE;
                    else
                        state <= S_VTX_WAIT;
                end

                S_VTX_PIPE: begin
                    if (settle == VTX_SETTLE)
                        state <= S_VTX_WAIT;
                    else
                        settle <= settle + 4'd1;
                end

                S_VTX_WAIT: begin
                    if (proj_valid) begin
                        if ({1'b0, vtx_addr} == vtx_last_idx) begin
                            state <= S_PUBLISH;
                        end else begin
                            vtx_addr <= vtx_addr + 1'b1;
                            state    <= S_VTX_START;
                        end
                    end
                end

                S_PUBLISH: begin
                    tri_addr <= {TRI_ADDR_BITS{1'b0}};
                    settle   <= 4'd0;
                    if (PIPELINED || MESH_READ_LATENCY > 0)
                        state <= S_TRI_WAIT;
                    else
                        state <= S_TRI_SCAN;
                end

                S_TRI_WAIT: begin
                    if (settle == TRI_SETTLE)
                        state <= S_TRI_SCAN;
                    else
                        settle <= settle + 4'd1;
                end

                S_TRI_SCAN: begin
                    if (advance) begin
                        if (visible) begin
                            pending       <= {v0, out_v1, out_v2, tri_in_material, tri_in_attr};
                            pending_valid <= 1'b1;
                        end
                        if ({1'b0, tri_addr} == tri_last_idx) begin
                            state <= S_SEND_LAST;
                        end else begin
                            tri_addr <= tri_addr + 1'b1;
                            settle   <= 4'd0;
                            if (PIPELINED || MESH_READ_LATENCY > 0)
                                state <= S_TRI_WAIT;
                        end
                    end
                end

                S_SEND_LAST: begin
                    if (offer_ready)
                        state <= S_WAIT_DONE;
                end

                S_WAIT_DONE: begin
                    if (tri_frame_done)
                        state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
