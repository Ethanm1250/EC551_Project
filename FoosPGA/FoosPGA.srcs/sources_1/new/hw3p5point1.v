module half_adder (a, b, s, c);
    input  a, b;
    output s, c;
    xor (s, a, b);
    and (c, a, b);
endmodule

module full_adder (a, b, cin, s, cout);
    input  a, b, cin;
    output s, cout;
    wire   t1, t2, t3;
    xor (t1, a, b);
    xor (s, t1, cin);
    and (t2, a, b);
    and (t3, t1, cin);
    or  (cout, t2, t3);
endmodule

module ones_count_struct (in, count);
    input  [3:0] in;
    output [2:0] count;
    wire   s1, c1, c2;

    full_adder fa0 (in[0], in[1], in[2], s1, c1);  // add first 3 bits
    half_adder ha0 (s1, in[3], count[0], c2);      // add 4th bit
    half_adder ha1 (c1, c2, count[1], count[2]);   // combine carries
endmodule