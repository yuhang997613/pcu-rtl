cd /mnt/c/Users/lenovo/WorkBuddy/Claw/brain/WeaveSummer
yosys -p 'read_verilog -sv qis_rtl/sec_unit.v; synth -top sec_unit; stat' > qis_rtl/synth_sec/sec_unit.log 2>&1
yosys -p 'read_verilog -sv qis_rtl/band_crypto.v; synth -top band_crypto; stat' > qis_rtl/synth_sec/band_crypto.log 2>&1
echo DONE