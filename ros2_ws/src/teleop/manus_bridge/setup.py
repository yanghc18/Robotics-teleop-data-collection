from setuptools import setup

package_name = 'manus_bridge'

setup(
    name=package_name,
    version='0.1.0',
    packages=[package_name],
    data_files=[
        ('share/ament_index/resource_index/packages', ['resource/' + package_name]),
        ('share/' + package_name, ['package.xml']),
    ],
    install_requires=['setuptools'],
    tests_require=['pytest'],
    zip_safe=True,
    maintainer='Robotics-teleop-data-collection',
    maintainer_email='noreply@example.com',
    description='Manus gloves (manus_ros2) -> HandSkeleton.',
    license='Apache-2.0',
    entry_points={'console_scripts': ['manus_bridge_node = manus_bridge.manus_bridge_node:main']},
)
