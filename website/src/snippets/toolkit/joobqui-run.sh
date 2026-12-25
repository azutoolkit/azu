docker run -d --name joobqui --restart unless-stopped \
  -p 127.0.0.1:4000:4000 -v joobqui-data:/data \
  --read-only --tmpfs /tmp:size=16m,noexec,nosuid --cap-drop ALL --security-opt no-new-privileges \
  --init --stop-timeout 60 \
  ghcr.io/azutoolkit/joobqui-selfhosted:vX.Y.Z
docker logs joobqui     # the one-time setup code
