# 先在 code_fixed 跑：python gen_stack_pat.py（預設 128x128；--synth 用自製位移；--th 調門檻）
# 參數要和 gen_stack_pat.py 印出的一致
vcs -R +v2k -full64 -f sim_stack.f -debug_access+all +define+IMG_W=128 +define+IMG_H=128 +define+STAR_TH=2000 -l vcs_STACK.log

# 1024x1024：python gen_stack_pat.py --size 1024 後
# vcs -R +v2k -full64 -f sim_stack.f -debug_access+all +define+IMG_W=1024 +define+IMG_H=1024 -l vcs_STACK_1024.log
# iverilog：iverilog -g2005 -DIMG_W=128 -DIMG_H=128 -o stack.vvp -f sim_stack.f && vvp stack.vvp
