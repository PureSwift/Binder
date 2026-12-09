# The C target, compiled into libBinder. Binder is built without library
# evolution, so whatever imports it imports CBinder as well: its headers and
# module map install beside the Swift modules.

add_library(CBinder OBJECT
  binder.c)

target_include_directories(CBinder PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR}/include)

install(DIRECTORY include/
  DESTINATION ${BINDER_INSTALL_CMODULEDIR}/CBinder)
