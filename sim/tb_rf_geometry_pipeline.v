`timescale 1ns/1ps
`include "rf_defs.vh"

// Testbench: Verifies rf_geometry_pipeline + demo_cube_scene.
// Checks 3D rotation, projection, backface culling, CCW output winding,
// multi-frame update, and empty-frame handling.
module tb_rf_geometry_pipeline;
    localparam integer VTX_BITS = 8;
    localparam integer TRI_BITS = 8;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg frame_tick = 1'b0;
    reg animate_en = 1'b1;
    reg force_empty = 1'b0;

    wire [9*`RF_COEFF_WIDTH-1:0]      model_matrix, camera_matrix;
    wire signed [`RF_COORD_WIDTH-1:0] model_tx, model_ty, model_tz;
    wire signed [`RF_COORD_WIDTH-1:0] camera_tx, camera_ty, camera_tz;
    wire [VTX_BITS:0]                 mesh_vtx_cnt;
    wire [TRI_BITS:0]                 mesh_tri_cnt;
    wire [VTX_BITS-1:0]               vtx_addr, tri_i0, tri_i1, tri_i2;
    wire signed [`RF_COORD_WIDTH-1:0] vtx_x, vtx_y, vtx_z;
    wire [TRI_BITS-1:0]               tri_addr;
    wire [`RF_MAT_WIDTH-1:0]          tri_in_mat;
    wire [`RF_ATTR_WIDTH-1:0]         tri_in_attr;

    demo_cube_scene #(
        .VTX_ADDR_BITS(VTX_BITS),
        .TRI_ADDR_BITS(TRI_BITS),
        .INIT_YAW(8'd20),
        .INIT_PITCH(8'd16),
        .YAW_STEP(8'd10),
        .PITCH_STEP(8'd6)
    ) u_scene (
        .clk(clk), .rst(rst), .frame_tick(frame_tick), .animate_en(animate_en),
        .model_matrix(model_matrix),
        .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
        .camera_matrix(camera_matrix),
        .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
        .mesh_vertex_count(mesh_vtx_cnt), .mesh_tri_count(mesh_tri_cnt),
        .vtx_addr(vtx_addr), .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
        .tri_addr(tri_addr), .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
        .tri_in_material(tri_in_mat), .tri_in_attr(tri_in_attr)
    );

    wire busy, prep_timeout;
    wire tri_valid, tri_frame_done;
    reg  tri_ready = 1'b1;
    wire signed [`RF_COORD_WIDTH-1:0] tri_x0, tri_y0, tri_z0;
    wire signed [`RF_COORD_WIDTH-1:0] tri_x1, tri_y1, tri_z1;
    wire signed [`RF_COORD_WIDTH-1:0] tri_x2, tri_y2, tri_z2;
    wire [`RF_MAT_WIDTH-1:0]          tri_material;
    wire [`RF_ATTR_WIDTH-1:0]         tri_attr;

    rf_geometry_pipeline #(
        .VERTEX_ADDR_BITS(VTX_BITS),
        .TRI_ADDR_BITS(TRI_BITS),
        .MESH_READ_LATENCY(0),
        .PIPELINED(1),
        .CULL_MODE(`RF_CULL_BACK_CCW)
    ) u_dut (
        .clk(clk), .rst(rst), .frame_tick(frame_tick),
        .model_matrix(model_matrix),
        .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
        .camera_matrix(camera_matrix),
        .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
        .mesh_vertex_count(force_empty ? 9'd0 : mesh_vtx_cnt),
        .mesh_tri_count(force_empty ? 9'd0 : mesh_tri_cnt),
        .vtx_addr(vtx_addr), .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
        .tri_addr(tri_addr), .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
        .tri_in_material(tri_in_mat), .tri_in_attr(tri_in_attr),
        .busy(busy), .prep_timeout(prep_timeout),
        .tri_valid(tri_valid), .tri_ready(tri_ready), .tri_frame_done(tri_frame_done),
        .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
        .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
        .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
        .tri_material(tri_material), .tri_attr(tri_attr)
    );

    integer tri_cnt;
    integer errors = 0;
    reg signed [`RF_COORD_WIDTH-1:0] f0_first_x0, f1_first_x0;
    reg signed [42:0] area_chk;

    task run_frame;
        input integer expected_min;
        input integer expected_max;
        input integer apply_stall;
        output reg signed [`RF_COORD_WIDTH-1:0] first_x0;
        integer cyc;
        begin
            tri_cnt  = 0;
            first_x0 = 0;
            @(negedge clk); frame_tick = 1'b1;
            @(negedge clk); frame_tick = 1'b0;
            cyc = 0;
            while (!tri_frame_done && cyc < 5000) begin
                @(posedge clk);
                if (apply_stall)
                    tri_ready <= (cyc % 3 != 0);
                else
                    tri_ready <= 1'b1;
                if (tri_valid && tri_ready) begin
                    if (tri_cnt == 0)
                        first_x0 = tri_x0;
                    area_chk = ($signed(tri_x1 - tri_x0) * $signed(tri_y2 - tri_y0)) -
                               ($signed(tri_y1 - tri_y0) * $signed(tri_x2 - tri_x0));
                    if (area_chk >= 0) begin
                        $display("FAIL: Emitted triangle %0d has non-CCW area %0d", tri_cnt, area_chk);
                        errors = errors + 1;
                    end
                    tri_cnt = tri_cnt + 1;
                end
                if (prep_timeout) begin
                    $display("FAIL: Unexpected prep_timeout");
                    errors = errors + 1;
                end
                cyc = cyc + 1;
            end
            tri_ready <= 1'b1;
            if (!tri_frame_done) begin
                $display("FAIL: Timed out waiting for tri_frame_done");
                errors = errors + 1;
            end
            if (tri_cnt < expected_min || tri_cnt > expected_max) begin
                $display("FAIL: Expected %0d..%0d triangles, got %0d", expected_min, expected_max, tri_cnt);
                errors = errors + 1;
            end else begin
                $display("INFO: Frame completed in %0d cycles with %0d visible triangles (first_x0=%0d)",
                         cyc, tri_cnt, first_x0);
            end
            repeat (4) @(posedge clk);
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (2) @(posedge clk);

        // Frame 0: Cube + background quad (3 cube faces = 6 tris + 2 bg tris = 8 visible tris)
        run_frame(6, 10, 0, f0_first_x0);

        // Frame 1: Rotated with backpressure stalls on tri_ready
        run_frame(6, 10, 1, f1_first_x0);
        if (f0_first_x0 == f1_first_x0) begin
            $display("FAIL: Rotation did not change projected coordinates!");
            errors = errors + 1;
        end

        // Frame 2: Empty mesh frame must cleanly emit tri_frame_done with 0 triangles
        force_empty = 1'b1;
        run_frame(0, 0, 0, f1_first_x0);

        if (errors == 0)
            $display("PASS: tb_rf_geometry_pipeline");
        else
            $display("FAIL: tb_rf_geometry_pipeline (%0d errors)", errors);
        $finish;
    end
endmodule
