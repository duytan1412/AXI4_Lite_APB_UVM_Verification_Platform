`timescale 1ns/1ps
package gpio_model_pkg;
    function automatic bit gpio_valid(input logic [31:0] address);
        return address == 0 || address == 4 || address == 8 || address == 12;
    endfunction

    function automatic logic [31:0] gpio_next(input logic [31:0] address,
                                              input logic [31:0] previous,
                                              input logic [31:0] data,
                                              input logic [3:0] strobe);
        logic [31:0] result;
        result = previous;
        for (integer lane = 0; lane < 4; lane++) begin
            if (strobe[lane]) begin
                case (address)
                    0, 4: result[8*lane +: 8] = data[8*lane +: 8];
                    8: result[8*lane +: 8] = previous[8*lane +: 8] | data[8*lane +: 8];
                    12: result[8*lane +: 8] = previous[8*lane +: 8] & ~data[8*lane +: 8];
                    default: begin end
                endcase
            end
        end
        return result;
    endfunction

    function automatic logic [31:0] gpio_read(input logic [31:0] address,
                                              input logic [31:0] data,
                                              input logic [31:0] direction);
        case (address)
            0: return data;
            4: return direction;
            default: return 0;
        endcase
    endfunction
endpackage
