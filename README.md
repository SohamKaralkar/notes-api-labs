# notes-api — student labs

Hands-on manifests for the Kubernetes course. The app ships as a public,
pre-built, multi-arch image (`ghcr.io/sohamkaralkar/notes-api`) — you deploy it, you never build it.

**Start here:** [`STUDENT.md`](./STUDENT.md).

```bash
bash cluster/create-cluster.sh              # cluster + ingress + metrics, in one command
cd ingress && kubectl apply -f manifests/   # deploy the first lecture
curl -H 'Host: notes.localhost' http://localhost:8080/
```

Each **topic-named folder** is one lecture: a `WALKTHROUGH.md` (follow it — command, expected output,
and what it means), the `manifests/`, and a `beats.sh` (played by `demo.sh`). Do them in the order
listed in `STUDENT.md` — the app grows one version per lecture.
