cmake_minimum_required(VERSION 3.16)
project(openarm_o6_bringup NONE)

find_package(ament_cmake REQUIRED)

install(DIRECTORY config launch DESTINATION share/${PROJECT_NAME})
install(PROGRAMS scripts/go_ready.py scripts/o6_count.py scripts/arm_pose.py scripts/demo_arms_hands.py scripts/teleop_enable.sh DESTINATION lib/${PROJECT_NAME})

ament_package()
