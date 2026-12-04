# -*- mode: ruby -*-
Vagrant.configure("2") do |config|
  config.vm.box = "ubuntu/jammy64"
  config.vm.hostname = "servidor-so-grupo"
  config.vm.boot_timeout = 420
  config.ssh.insert_key = true

  config.vm.network "forwarded_port", guest: 22, host: 2222,
    host_ip: "127.0.0.1", id: "ssh", auto_correct: true
  config.vm.synced_folder ".", "/vagrant", disabled: true
  config.vm.synced_folder "./resultados", "/vagrant/resultados",
    type: "virtualbox", disabled: ENV["SO_BOOTSTRAP"] == "1"
  config.vm.disk :disk, size: "15GB", primary: true

  config.vm.provider "virtualbox" do |vb|
    vb.name = "servidor-so-grupo"
    vb.cpus = 2
    vb.memory = 1024
    vb.gui = false
  end

  config.vm.provision "shell", inline: "mkdir -p /tmp/so-lab-scripts",
    privileged: false
  Dir.glob(File.join(__dir__, "scripts", "*.{sh,py}")).sort.each do |script|
    config.vm.provision "file", source: script,
      destination: "/tmp/so-lab-scripts/#{File.basename(script)}"
  end
  config.vm.provision "shell", path: "provision/setup_server.sh"
end
