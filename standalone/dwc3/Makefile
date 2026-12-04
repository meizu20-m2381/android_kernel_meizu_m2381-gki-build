ccflags-y := -I$(src) -I$(VENDOR_INC) -I$(VENDOR_INC)/uapi -DCONFIG_USB_DWC3_QCOM_GSI=1
obj-m := dwc3_m2381.o
dwc3_m2381-y := core.o gadget-gsi.o trace.o host.o gadget.o ep0.o drd.o debugfs.o dwc3-qcom-legacy.o
