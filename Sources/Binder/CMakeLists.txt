file(GLOB_RECURSE sources CONFIGURE_DEPENDS *.swift)

add_library(Binder
  ${sources}
  $<TARGET_OBJECTS:CBinder>)

set_target_properties(Binder PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_Swift_MODULE_DIRECTORY})

target_include_directories(Binder PRIVATE
  $<TARGET_PROPERTY:CBinder,INTERFACE_INCLUDE_DIRECTORIES>)

# Socket is the installed library, found with the system module the
# compiler's flags point at.
target_link_libraries(Binder PUBLIC Socket)

if(TARGET SwiftSystem::SystemPackage)
  target_link_libraries(Binder PUBLIC SwiftSystem::SystemPackage)
else()
  target_link_libraries(Binder PUBLIC System)
endif()

install(TARGETS Binder
  ARCHIVE DESTINATION ${BINDER_INSTALL_LIBDIR}
  LIBRARY DESTINATION ${BINDER_INSTALL_LIBDIR}
  RUNTIME DESTINATION bin)
install(FILES
    ${CMAKE_Swift_MODULE_DIRECTORY}/Binder.swiftmodule
    ${CMAKE_Swift_MODULE_DIRECTORY}/Binder.swiftdoc
  DESTINATION ${BINDER_INSTALL_SWIFTMODULEDIR}
  OPTIONAL)
