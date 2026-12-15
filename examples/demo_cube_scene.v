`timescale 1ns/1ps
`include "rf_defs.vh"

// Reference 3D Scene Example: Rotating Shaded Multi-Face Cube + Pedestal Slab.
// Demonstrates how to implement a clean pull-interface mesh provider and
// Q2.16 3D rotation matrix generator for rf_geometry_pipeline / rf_render_system.
//
// Geometry:
//   - Vertices 0..7 : Cube of side 160 local units centered at (0, 0, +40)
//   - Vertices 8..11: Floor pedestal quad at Z = -90 (checkerboard material 5)
//   - Triangles 0..11: 6 color-coded faces of the cube (material 3, attr 0..5)
//   - Triangles 12..13: Floor pedestal quad (material 5, attr 4)
module demo_cube_scene #(
    parameter integer VTX_ADDR_BITS = 10,
    parameter integer TRI_ADDR_BITS = 10,
    parameter [7:0]   INIT_YAW      = 8'd24,
    parameter [7:0]   INIT_PITCH    = 8'd18,
    parameter [7:0]   YAW_STEP      = 8'd2,
    parameter [7:0]   PITCH_STEP    = 8'd1
) (
    input  wire clk,
    input  wire rst,
    input  wire frame_tick,
    input  wire animate_en,

    // Transform outputs to rf_render_system
    output wire [9*`RF_COEFF_WIDTH-1:0]      model_matrix,
    output wire signed [`RF_COORD_WIDTH-1:0] model_tx, model_ty, model_tz,
    output wire [9*`RF_COEFF_WIDTH-1:0]      camera_matrix,
    output wire signed [`RF_COORD_WIDTH-1:0] camera_tx, camera_ty, camera_tz,
    output wire [VTX_ADDR_BITS:0]            mesh_vertex_count,
    output wire [TRI_ADDR_BITS:0]            mesh_tri_count,

    // Pull Mesh Read Ports
    input  wire [VTX_ADDR_BITS-1:0]          vtx_addr,
    output reg  signed [`RF_COORD_WIDTH-1:0] vtx_x, vtx_y, vtx_z,
    input  wire [TRI_ADDR_BITS-1:0]          tri_addr,
    output reg  [VTX_ADDR_BITS-1:0]          tri_i0, tri_i1, tri_i2,
    output reg  [`RF_MAT_WIDTH-1:0]          tri_in_material,
    output reg  [`RF_ATTR_WIDTH-1:0]         tri_in_attr
);
    // 256-step full-circle quarter-wave sine LUT (signed Q2.16, 1.0 = 65536)
    function signed [17:0] sin_q16;
        input [7:0] angle;
        reg [5:0] q;
        reg signed [17:0] mag;
        begin
            q = angle[6] ? (~angle[5:0]) : angle[5:0];
            // Exact sin(k * pi/128) * 65536 for k = 0..63 (64 entries)
            if (angle[6] && angle[5:0] == 6'd0)
                mag = 18'sd65536;
            else begin
                case (q)
                    6'd0:  mag = 18'sd0;     6'd1:  mag = 18'sd1608;  6'd2:  mag = 18'sd3216;  6'd3:  mag = 18'sd4821;
                    6'd4:  mag = 18'sd6424;  6'd5:  mag = 18'sd8022;  6'd6:  mag = 18'sd9616;  6'd7:  mag = 18'sd11204;
                    6'd8:  mag = 18'sd12785; 6'd9:  mag = 18'sd14359; 6'd10: mag = 18'sd15924; 6'd11: mag = 18'sd17479;
                    6'd12: mag = 18'sd19024; 6'd13: mag = 18'sd20557; 6'd14: mag = 18'sd22078; 6'd15: mag = 18'sd23586;
                    6'd16: mag = 18'sd25080; 6'd17: mag = 18'sd26558; 6'd18: mag = 18'sd28020; 6'd19: mag = 18'sd29466;
                    6'd20: mag = 18'sd30893; 6'd21: mag = 18'sd32303; 6'd22: mag = 18'sd33692; 6'd23: mag = 18'sd35062;
                    6'd24: mag = 18'sd36410; 6'd25: mag = 18'sd37736; 6'd26: mag = 18'sd39040; 6'd27: mag = 18'sd40320;
                    6'd28: mag = 18'sd41576; 6'd29: mag = 18'sd42806; 6'd30: mag = 18'sd44011; 6'd31: mag = 18'sd45190;
                    6'd32: mag = 18'sd46341; 6'd33: mag = 18'sd47464; 6'd34: mag = 18'sd48559; 6'd35: mag = 18'sd49624;
                    6'd36: mag = 18'sd50660; 6'd37: mag = 18'sd51665; 6'd38: mag = 18'sd52639; 6'd39: mag = 18'sd53581;
                    6'd40: mag = 18'sd54491; 6'd41: mag = 18'sd55368; 6'd42: mag = 18'sd56212; 6'd43: mag = 18'sd57022;
                    6'd44: mag = 18'sd57798; 6'd45: mag = 18'sd58538; 6'd46: mag = 18'sd59244; 6'd47: mag = 18'sd59914;
                    6'd48: mag = 18'sd60547; 6'd49: mag = 18'sd61145; 6'd50: mag = 18'sd61705; 6'd51: mag = 18'sd62228;
                    6'd52: mag = 18'sd62714; 6'd53: mag = 18'sd63162; 6'd54: mag = 18'sd63572; 6'd55: mag = 18'sd63944;
                    6'd56: mag = 18'sd64277; 6'd57: mag = 18'sd64571; 6'd58: mag = 18'sd64827; 6'd59: mag = 18'sd65043;
                    6'd60: mag = 18'sd65220; 6'd61: mag = 18'sd65358; 6'd62: mag = 18'sd65457; 6'd63: mag = 18'sd65516;
                    default: mag = 18'sd0;
                endcase
            end
            sin_q16 = angle[7] ? -mag : mag;
        end
    endfunction

    function signed [17:0] q16_mul;
        input signed [17:0] a, b;
        reg signed [35:0] p;
        begin
            p = a * b;
            q16_mul = (p + 36'sd32768) >>> 16;
        end
    endfunction

    reg [7:0] yaw, pitch;
    always @(posedge clk) begin
        if (rst) begin
            yaw   <= INIT_YAW;
            pitch <= INIT_PITCH;
        end else if (frame_tick && animate_en) begin
            yaw   <= yaw   + YAW_STEP;
            pitch <= pitch + PITCH_STEP;
        end
    end

    wire signed [17:0] sy_w = sin_q16(yaw);
    wire signed [17:0] cy_w = sin_q16(yaw + 8'd64);
    wire signed [17:0] sp_w = sin_q16(pitch);
    wire signed [17:0] cp_w = sin_q16(pitch + 8'd64);

    // 2-stage pipeline (trig LUT -> Q2.16 products -> matrix reg) for 100+ MHz Fmax
    reg signed [17:0] sy, cy, sp, cp;
    reg [9*`RF_COEFF_WIDTH-1:0] model_matrix_q;
    always @(posedge clk) begin
        sy <= sy_w;
        cy <= cy_w;
        sp <= sp_w;
        cp <= cp_w;
        model_matrix_q <= {
            cy,  q16_mul(sy, sp),  q16_mul(sy, cp),
            18'sd0, cp,           -sp,
           -sy,  q16_mul(cy, sp),  q16_mul(cy, cp)
        };
    end

    // Rotation matrix M = Ry(yaw) * Rx(pitch), row-major Q2.16
    assign model_matrix = model_matrix_q;

    assign model_tx = 20'sd0;
    assign model_ty = 20'sd0;
    assign model_tz = 20'sd0;

    // Slight top-down viewing camera (Identity looks down -Z, positive Z is depth)
    assign camera_matrix = `RF_IDENTITY_MAT3;
    assign camera_tx     = 20'sd0;
    assign camera_ty     = 20'sd0;
    assign camera_tz     = 20'sd0;

    assign mesh_vertex_count = 12;
    assign mesh_tri_count    = 14;

    // Q10.10 coordinate helper: val << 10
    localparam signed [19:0] C_P =  20'sd102400; // +100.0
    localparam signed [19:0] C_N = -20'sd102400; // -100.0
    localparam signed [19:0] F_P =  20'sd184320; // +180.0
    localparam signed [19:0] F_N = -20'sd184320; // -180.0
    localparam signed [19:0] F_Z =  20'sd133120; // +130.0 (further back in +Z depth)

    // Vertex ROM (Right-handed local coordinates; in identity camera +X right, +Y up, +Z farther)
    always @* begin
        case (vtx_addr[3:0])
            // Front face (Z = -100, nearer)
            4'd0: begin vtx_x = C_N; vtx_y = C_N; vtx_z = C_N; end
            4'd1: begin vtx_x = C_P; vtx_y = C_N; vtx_z = C_N; end
            4'd2: begin vtx_x = C_P; vtx_y = C_P; vtx_z = C_N; end
            4'd3: begin vtx_x = C_N; vtx_y = C_P; vtx_z = C_N; end
            // Back face (Z = +100, farther)
            4'd4: begin vtx_x = C_N; vtx_y = C_N; vtx_z = C_P; end
            4'd5: begin vtx_x = C_P; vtx_y = C_N; vtx_z = C_P; end
            4'd6: begin vtx_x = C_P; vtx_y = C_P; vtx_z = C_P; end
            4'd7: begin vtx_x = C_N; vtx_y = C_P; vtx_z = C_P; end
            // Background checkerboard quad (Z = +130)
            4'd8:  begin vtx_x = F_N; vtx_y = F_N; vtx_z = F_Z; end
            4'd9:  begin vtx_x = F_P; vtx_y = F_N; vtx_z = F_Z; end
            4'd10: begin vtx_x = F_P; vtx_y = F_P; vtx_z = F_Z; end
            4'd11: begin vtx_x = F_N; vtx_y = F_P; vtx_z = F_Z; end
            default: begin vtx_x = 20'sd0; vtx_y = 20'sd0; vtx_z = 20'sd0; end
        endcase
    end

    // Triangle Index ROM (CCW winding when viewed from outside in Y-down screen space)
    // Remember INVERT_Y=1 flips +Y up -> -Y screen, so (v0->v1->v2) CCW in Y-up
    // maps to negative signed_area in Y-down (visible under RF_CULL_BACK_CCW).
    always @* begin
        tri_i0 = 0; tri_i1 = 0; tri_i2 = 0;
        tri_in_material = 4'd3;
        tri_in_attr     = 4'd0;
        case (tri_addr[3:0])
            // Front face (-Z): Crimson (attr 0)
            4'd0:  begin tri_i0 = 0; tri_i1 = 1; tri_i2 = 2; tri_in_material = 4'd3; tri_in_attr = 4'd0; end
            4'd1:  begin tri_i0 = 0; tri_i1 = 2; tri_i2 = 3; tri_in_material = 4'd3; tri_in_attr = 4'd0; end
            // Back face (+Z): Emerald (attr 1)
            4'd2:  begin tri_i0 = 5; tri_i1 = 4; tri_i2 = 7; tri_in_material = 4'd3; tri_in_attr = 4'd1; end
            4'd3:  begin tri_i0 = 5; tri_i1 = 7; tri_i2 = 6; tri_in_material = 4'd3; tri_in_attr = 4'd1; end
            // Right face (+X): Azure (attr 2)
            4'd4:  begin tri_i0 = 1; tri_i1 = 5; tri_i2 = 6; tri_in_material = 4'd3; tri_in_attr = 4'd2; end
            4'd5:  begin tri_i0 = 1; tri_i1 = 6; tri_i2 = 2; tri_in_material = 4'd3; tri_in_attr = 4'd2; end
            // Left face (-X): Amber Gold (attr 3)
            4'd6:  begin tri_i0 = 4; tri_i1 = 0; tri_i2 = 3; tri_in_material = 4'd3; tri_in_attr = 4'd3; end
            4'd7:  begin tri_i0 = 4; tri_i1 = 3; tri_i2 = 7; tri_in_material = 4'd3; tri_in_attr = 4'd3; end
            // Top face (+Y): Cyan (attr 4)
            4'd8:  begin tri_i0 = 3; tri_i1 = 2; tri_i2 = 6; tri_in_material = 4'd3; tri_in_attr = 4'd4; end
            4'd9:  begin tri_i0 = 3; tri_i1 = 6; tri_i2 = 7; tri_in_material = 4'd3; tri_in_attr = 4'd4; end
            // Bottom face (-Y): Magenta (attr 5)
            4'd10: begin tri_i0 = 4; tri_i1 = 5; tri_i2 = 1; tri_in_material = 4'd3; tri_in_attr = 4'd5; end
            4'd11: begin tri_i0 = 4; tri_i1 = 1; tri_i2 = 0; tri_in_material = 4'd3; tri_in_attr = 4'd5; end
            // Background checkerboard plane (material 5, attr 10)
            4'd12: begin tri_i0 = 8; tri_i1 = 9;  tri_i2 = 10; tri_in_material = 4'd5; tri_in_attr = 4'd10; end
            4'd13: begin tri_i0 = 8; tri_i1 = 10; tri_i2 = 11; tri_in_material = 4'd5; tri_in_attr = 4'd10; end
            default: begin end
        endcase
    end
endmodule
