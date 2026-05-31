# Rosepot

Locked down Jupyter Lab image for AI olympiad competitions by blocking the following:

- No terminal, no internet access, no download of files except of safetensors or csv

The goal is to:

- Block use of agentic coding by making it difficult to exfiltrate notebook code and data
- Block internet access entirely within the jupyter instance 

While still allowing these to occur:

- Download of CSV / safetensors for submissions to a competition web portal
- The same competition data mounted per student on startup, but not baked into the container image

Assumptions:
- The Jupyter Lab instance will be provisioned by an organizing team. 
- Students are only given kiosk mode access to the Jupyter Lab interface, however it will be on their own laptops, i.e. not a controlled environment. Students dont have direct SSH access.
- Students are allowed use of AI web platforms, however agentic coding that directly edits their code is not allowed
- The Jupyter Lab instance config here will be public info and thus should not contain any sensitive info / competition-specific info

## Testing

Build image with `make build` and then up the container with `make devup`. Run automated tests that up the container and tests for lockdown checks with `make devtest`.

## Mounting data

Suggested to mount data volumes onto `/home/jovyan/work/data` as read only. Any dirs under `/work` will be visible in the Jupyter file browser to students.

Note: make sure the mounted data volume is readable by all users, or owned by uid 1000 which is the expected container host
